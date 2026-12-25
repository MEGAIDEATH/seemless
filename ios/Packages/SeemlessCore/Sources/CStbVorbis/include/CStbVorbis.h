#ifndef CSTBVORBIS_H
#define CSTBVORBIS_H

/* A small wrapper around stb_vorbis (pull API). All positions are in frames (samples per channel). */

typedef struct sv_file sv_file;

/* Opens an Ogg Vorbis file. Returns NULL on failure and sets *error to the stb_vorbis error code. */
sv_file *sv_open(const char *path, int *error);
void sv_close(sv_file *f);
int sv_channels(sv_file *f);
int sv_sample_rate(sv_file *f);
/* Total length in frames, or 0 when unknown. */
long long sv_length(sv_file *f);
/* Sample-accurate seek. Returns 1 on success. */
int sv_seek(sv_file *f, long long frame);
/* Decodes up to max_frames interleaved float frames into dst. Returns frames decoded (0 at the end). */
int sv_read(sv_file *f, float *dst, int max_frames);
/* Vorbis comments ("TITLE=..."). */
int sv_comment_count(sv_file *f);
const char *sv_comment(sv_file *f, int index);

#endif
