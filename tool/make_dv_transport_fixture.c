// Synthetic transport test only. This is NOT compliant MEL/FEL Dolby Vision:
// it tags original HDR10 HEVC as P7 and appends a marker in an EL-type NAL.
// The regression verifies layer stripping and metadata removal without
// redistributing external video. Real MEL/FEL/device acceptance is separate.
#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/intreadwrite.h>
#include <string.h>

int main(int argc, char **argv) {
  if (argc != 3) return 2;
  AVFormatContext *input = NULL, *output = NULL;
  AVPacket *packet = av_packet_alloc();
  int err = avformat_open_input(&input, argv[1], NULL, NULL);
  if (err < 0) goto done;
  if ((err = avformat_find_stream_info(input, NULL)) < 0) goto done;
  int index = av_find_best_stream(input, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
  if (index < 0 || input->streams[index]->codecpar->codec_id != AV_CODEC_ID_HEVC) { err = -1; goto done; }
  if ((err = avformat_alloc_output_context2(&output, NULL, "mp4", argv[2])) < 0) goto done;
  AVStream *stream = avformat_new_stream(output, NULL);
  if (!stream) { err = -1; goto done; }
  if ((err = avcodec_parameters_copy(stream->codecpar, input->streams[index]->codecpar)) < 0) goto done;
  stream->time_base = input->streams[index]->time_base;
  size_t size = 0;
  AVDOVIDecoderConfigurationRecord *dv = av_dovi_alloc(&size);
  if (!dv) { err = -1; goto done; }
  dv->dv_version_major = 1; dv->dv_profile = 7; dv->dv_level = 6;
  dv->rpu_present_flag = dv->el_present_flag = dv->bl_present_flag = 1;
  dv->dv_bl_signal_compatibility_id = 6;
  if (!av_packet_side_data_add(&stream->codecpar->coded_side_data,
      &stream->codecpar->nb_coded_side_data, AV_PKT_DATA_DOVI_CONF, dv, size, 0)) {
    av_free(dv); err = -1; goto done;
  }
  output->strict_std_compliance = FF_COMPLIANCE_UNOFFICIAL;
  if ((err = avio_open(&output->pb, argv[2], AVIO_FLAG_WRITE)) < 0) goto done;
  if ((err = avformat_write_header(output, NULL)) < 0) goto done;
  const char marker[] = "OPX_SYNTHETIC_EL_LAYER";
  while ((err = av_read_frame(input, packet)) >= 0) {
    if (packet->stream_index == index) {
      int original = packet->size, extra = 6 + sizeof marker;
      if ((err = av_grow_packet(packet, extra)) < 0) goto done;
      AV_WB32(packet->data + original, 2 + sizeof marker);
      packet->data[original + 4] = 63 << 1;
      packet->data[original + 5] = 1;
      memcpy(packet->data + original + 6, marker, sizeof marker);
      av_packet_rescale_ts(packet, input->streams[index]->time_base, stream->time_base);
      packet->stream_index = 0; packet->pos = -1;
      err = av_interleaved_write_frame(output, packet);
    }
    av_packet_unref(packet);
    if (err < 0) goto done;
  }
  err = av_write_trailer(output);
done:
  av_packet_free(&packet);
  avformat_close_input(&input);
  if (output) { if (output->pb) avio_closep(&output->pb); avformat_free_context(output); }
  return err < 0 ? 1 : 0;
}
