#ifndef CHD_CDREADER_H
#define CHD_CDREADER_H

#include <rc_hash.h>
#include <stddef.h>
#include <stdint.h>

/* Makes `iterator` read disc images from CHD files (CD and DVD) instead of cue/bin. Call after rc_hash_initialize_iterator. */
void chd_cdreader_install(rc_hash_iterator_t* iterator);

/* A DVD or Blu-ray image in a CHD file, as one run of bytes. NULL for a CD's, a damaged one, or one that needs a parent file. */
typedef struct chd_image chd_image_t;
chd_image_t* chd_image_open(const char* path);
size_t chd_image_read(chd_image_t* image, uint64_t offset, void* buffer, size_t count);
void chd_image_close(chd_image_t* image);

#endif
