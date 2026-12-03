/* OpenPlayX UNI demuxer. Original glue, LGPL-2.1-or-later.
 * Render under a short-lived global mixer lock, then release all libmikmod
 * state before playback. Each demuxer owns an anonymous PCM spool, so seeking
 * and concurrent players never share the process-global tracker mixer. */
#include <mikmod.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>
#include "libavutil/intreadwrite.h"
#include "libavutil/mem.h"
#include "libavutil/mem.h"
#include "libavutil/thread.h"
#include "avformat.h"
#include "avio_internal.h"
#include "demux.h"
#include "internal.h"

typedef struct MikModContext {
    FILE *pcm;
    int64_t frames, position;
} MikModContext;

static AVMutex mixer_mutex = AV_MUTEX_INITIALIZER;
static int registered;

static int uni_probe(const AVProbeData *p)
{
    if (!memcmp(p->buf, "APUN", 4) && p->buf[4] == 1)
        return AVPROBE_SCORE_MAX;
    if (!memcmp(p->buf, "UN0", 3) && p->buf[3] >= '4' && p->buf[3] <= '6')
        return AVPROBE_SCORE_MAX;
    return 0;
}

static int uni_header(AVFormatContext *s)
{
    MikModContext *c = s->priv_data;
    MODULE *module = NULL;
    AVStream *st;
    int initialized = 0, ret = 0;
    int64_t length = avio_size(s->pb);
    uint8_t *input = NULL;
    SBYTE pcm[16384];
    if (length <= 0 || length > 32 * 1024 * 1024)
        return AVERROR_INVALIDDATA;
    input = av_malloc(length);
    if (!input) return AVERROR(ENOMEM);
    ret = ffio_read_size(s->pb, input, length);
    if (ret < 0) goto end;
    c->pcm = tmpfile();
    if (!c->pcm) { ret = AVERROR(errno); goto end; }

    ff_mutex_lock(&mixer_mutex);
    if (!registered) {
        MikMod_RegisterDriver(&drv_nos);
        MikMod_RegisterLoader(&load_uni);
        registered = 1;
    }
    md_device = 1;
    md_mixfreq = 48000;
    md_mode = DMODE_SOFT_MUSIC | DMODE_16BITS | DMODE_STEREO | DMODE_INTERP;
    if (MikMod_Init("")) { ret = AVERROR_EXTERNAL; goto unlock; }
    initialized = 1;
    module = Player_LoadMem((const char *)input, length, 64, 0);
    if (!module) { ret = AVERROR_INVALIDDATA; goto unlock; }
    av_dict_set(&s->metadata, "title", module->songname, 0);
    module->loop = 0;
    module->wrap = 0;
    Player_Start(module);
    while (Player_Active()) {
        ULONG bytes;
        if (s->interrupt_callback.callback && s->interrupt_callback.callback(s->interrupt_callback.opaque)) {
            ret = AVERROR_EXIT; break;
        }
        if (c->frames > 48000LL * 30 * 60) {
            av_log(s, AV_LOG_ERROR, "UNI exceeds the 30 minute rendering limit\n");
            ret = AVERROR(EFBIG); break;
        }
        bytes = VC_WriteBytes(pcm, sizeof(pcm));
        if (!bytes || bytes % 4 || fwrite(pcm, 1, bytes, c->pcm) != bytes) {
            ret = AVERROR(EIO); break;
        }
        c->frames += bytes / 4;
    }
    Player_Stop();
unlock:
    if (module) Player_Free(module);
    if (initialized) MikMod_Exit();
    ff_mutex_unlock(&mixer_mutex);
    if (ret < 0) goto end;
    if (!c->frames || fseek(c->pcm, 0, SEEK_SET)) { ret = AVERROR_INVALIDDATA; goto end; }
    st = avformat_new_stream(s, NULL);
    if (!st) { ret = AVERROR(ENOMEM); goto end; }
    st->codecpar->codec_type = AVMEDIA_TYPE_AUDIO;
    st->codecpar->codec_id = AV_CODEC_ID_PCM_S16LE;
    st->codecpar->sample_rate = 48000;
    st->codecpar->ch_layout = (AVChannelLayout)AV_CHANNEL_LAYOUT_STEREO;
    st->codecpar->bits_per_coded_sample = 16;
    st->codecpar->block_align = 4;
    st->codecpar->bit_rate = 48000 * 4 * 8;
    st->duration = c->frames;
    st->start_time = 0;
    avpriv_set_pts_info(st, 64, 1, 48000);
end:
    av_free(input);
    if (ret < 0 && c->pcm) { fclose(c->pcm); c->pcm = NULL; }
    return ret < 0 ? ret : 0;
}

static int uni_packet(AVFormatContext *s, AVPacket *pkt)
{
    MikModContext *c = s->priv_data;
    int ret, size;
    if (c->position >= c->frames) return AVERROR_EOF;
    size = FFMIN(4096, c->frames - c->position) * 4;
    ret = av_new_packet(pkt, size);
    if (ret < 0) return ret;
    if (fread(pkt->data, 1, size, c->pcm) != size) return AVERROR(EIO);
    pkt->stream_index = 0;
    pkt->pts = pkt->dts = c->position;
    pkt->duration = size / 4;
    c->position += pkt->duration;
    return 0;
}

static int uni_seek(AVFormatContext *s, int stream, int64_t timestamp, int flags)
{
    MikModContext *c = s->priv_data;
    if (flags & AVSEEK_FLAG_BYTE) return AVERROR(ENOSYS);
    timestamp = av_clip64(timestamp, 0, c->frames);
    if (fseek(c->pcm, (long)(timestamp * 4), SEEK_SET)) return AVERROR(EIO);
    c->position = timestamp;
    return 0;
}

static int uni_close(AVFormatContext *s)
{
    MikModContext *c = s->priv_data;
    if (c->pcm) fclose(c->pcm);
    c->pcm = NULL;
    return 0;
}

const FFInputFormat ff_libmikmod_demuxer = {
    .p.name = "libmikmod",
    .p.long_name = "UNIMod (libmikmod)",
    .p.extensions = "uni",
    .p.flags = AVFMT_NO_BYTE_SEEK,
    .priv_data_size = sizeof(MikModContext),
    .read_probe = uni_probe,
    .read_header = uni_header,
    .read_packet = uni_packet,
    .read_seek = uni_seek,
    .read_close = uni_close,
};
