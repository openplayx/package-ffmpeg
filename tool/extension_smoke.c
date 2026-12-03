// Development-only in-process smoke runner for host/device/simulator builds.
#include "opx_media.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <math.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <unistd.h>
#endif

static int run(const char *plan) {
  opx_media_job *job = NULL;
  int code = opx_media_job_create(plan, &job);
  if (code) return code;
  code = opx_media_job_start(job);
  if (code) { opx_media_job_destroy(job); return code; }
  opx_media_event event = {0};
  do {
    opx_media_job_poll(job, &event);
#if defined(_WIN32)
    Sleep(10);
#else
    usleep(10000);
#endif
  } while (event.state < 4);
  opx_media_job_join(job);
  opx_media_job_destroy(job);
  return event.state == 4 ? 0 : event.error ? event.error : -1;
}

static double now(void) {
#if defined(_WIN32)
  LARGE_INTEGER value, frequency;
  QueryPerformanceCounter(&value); QueryPerformanceFrequency(&frequency);
  return (double)value.QuadPart / frequency.QuadPart;
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return ts.tv_sec + ts.tv_nsec / 1e9;
#endif
}

static void le32(unsigned char *p, unsigned value) {
  for (int i = 0; i < 4; i++) p[i] = value >> (8 * i);
}

static int write_music(const char *directory) {
  char path[4096]; snprintf(path, sizeof path, "%s/music.wav", directory);
  FILE *file = fopen(path, "wb"); if (!file) return -1;
  const int rate = 11025, samples = rate * 24;
  unsigned char header[44] = {0};
  memcpy(header, "RIFF", 4); memcpy(header + 8, "WAVEfmt ", 8);
  memcpy(header + 36, "data", 4);
  le32(header + 4, 36 + samples * 2); le32(header + 16, 16);
  header[20] = header[22] = 1; header[32] = 2; header[34] = 16;
  le32(header + 24, rate); le32(header + 28, rate * 2); le32(header + 40, samples * 2);
  fwrite(header, 1, sizeof header, file);
  for (int i = 0; i < samples; i++) {
    double frequency = 220 * pow(2, ((i / (rate / 3)) % 19) / 12.0);
    int sample = (int)(sin(6.283185307179586 * frequency * i / rate) * 16000);
    unsigned char pcm[2] = {sample & 255, (sample >> 8) & 255};
    fwrite(pcm, 1, 2, file);
  }
  return fclose(file);
}

int main(int argc, char **argv) {
  if (argc != 3) { fprintf(stderr, "usage: extension_smoke fixtures-dir output-dir\n"); return 2; }
  const char *fixtures = argv[1], *out = argv[2];
  if (write_music(out)) return 2;
  char *caps = opx_media_capabilities();
  if (!caps || !strstr(caps, "\"libwebp\"") || !strstr(caps, "\"chromaprint\"") ||
      !strstr(caps, "\"zscale\"") || !strstr(caps, "\"dovi_split\"")) {
    fprintf(stderr, "required components unavailable\n"); return 3;
  }
  opx_media_string_free(caps);
  struct { const char *name, *input, *ext, *options; } cases[] = {
    {"webp", "test_video.mp4", "webp", "\"operation\":\"snapshot\",\"video_stream\":0,\"time_us\":500000,\"image_codec\":\"libwebp\""},
    {"animation", "test_video.mp4", "webp", "\"operation\":\"animated_preview\",\"video_stream\":0"},
    {"pq-snapshot", "hdr10.mp4", "jpg", "\"operation\":\"snapshot\",\"video_stream\":0,\"time_us\":500000"},
    {"hlg-snapshot", "hlg.mp4", "jpg", "\"operation\":\"snapshot\",\"video_stream\":0,\"time_us\":500000"},
    {"pq-transcode", "hdr10.mp4", "mp4", "\"operation\":\"transcode\",\"format\":\"mp4\",\"video_stream\":0,\"video_mode\":\"encode\",\"video_codec\":\"libx264\",\"end_us\":500000,\"max_long\":320,\"max_short\":180"},
    {"text-subtitles", "embedded-subtitles.mp4", "srt", "\"operation\":\"transcode\",\"format\":\"srt\",\"subtitle_stream\":1,\"subtitle_mode\":\"encode\",\"subtitle_codec\":\"subrip\""},
    {"pgs", "embedded-pgs.mks", "sup", "\"operation\":\"remux\",\"format\":\"sup\",\"subtitle_stream\":0,\"subtitle_mode\":\"copy\""},
    {"vobsub", "embedded-dvdsub.mks", "sub", "\"operation\":\"remux\",\"format\":\"vob\",\"subtitle_stream\":0,\"subtitle_mode\":\"copy\",\"subtitle_vobsub\":1"},
    {"fingerprint", "music.wav", "chroma", "\"operation\":\"transcode\",\"format\":\"chromaprint\",\"audio_stream\":0,\"audio_mode\":\"encode\",\"audio_codec\":\"pcm_s16le\",\"sample_rate\":11025,\"channels\":1"},
  };
  int failed = 0;
  for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
    char plan[8192];
    snprintf(plan, sizeof plan,
      "{\"input\":\"%s/%s\",\"output\":\"%s/%s.%s\",\"timeout_ms\":120000,%s}",
      !strcmp(cases[i].input, "music.wav") ? out : fixtures,
      cases[i].input, out, cases[i].name, cases[i].ext, cases[i].options);
    double started = now();
    int code = run(plan);
    printf("%s: %s (%d), %.3f s\n", cases[i].name, code ? "FAIL" : "PASS", code, now() - started);
    failed += code != 0;
  }
  return failed ? 1 : 0;
}
