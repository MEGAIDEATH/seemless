#include "CStbVorbis.h"
#include "stb_vorbis.inc"

struct sv_file { stb_vorbis *v; int channels; };

sv_file *sv_open(const char *path, int *error) {
    int err = 0;
    stb_vorbis *v = stb_vorbis_open_filename(path, &err, NULL);
    if (!v) { if (error) *error = err ? err : -1; return NULL; }
    sv_file *f = (sv_file *)malloc(sizeof(sv_file));
    if (!f) { stb_vorbis_close(v); if (error) *error = -2; return NULL; }
    f->v = v;
    f->channels = stb_vorbis_get_info(v).channels;
    if (error) *error = 0;
    return f;
}

void sv_close(sv_file *f) { if (f) { stb_vorbis_close(f->v); free(f); } }
int sv_channels(sv_file *f) { return f->channels; }
int sv_sample_rate(sv_file *f) { return (int)stb_vorbis_get_info(f->v).sample_rate; }
long long sv_length(sv_file *f) { return (long long)stb_vorbis_stream_length_in_samples64(f->v); }
int sv_seek(sv_file *f, long long frame) { return stb_vorbis_seek64(f->v, (stb_vorbis_int64)frame); }
int sv_read(sv_file *f, float *dst, int max_frames) {
    return stb_vorbis_get_samples_float_interleaved(f->v, f->channels, dst, max_frames * f->channels);
}
int sv_comment_count(sv_file *f) { return stb_vorbis_get_comment(f->v).comment_list_length; }
const char *sv_comment(sv_file *f, int index) {
    stb_vorbis_comment c = stb_vorbis_get_comment(f->v);
    return (index >= 0 && index < c.comment_list_length) ? c.comment_list[index] : "";
}
