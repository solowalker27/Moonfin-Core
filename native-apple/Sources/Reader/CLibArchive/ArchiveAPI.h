#ifndef MOONFIN_SYSTEM_ARCHIVE_API_H
#define MOONFIN_SYSTEM_ARCHIVE_API_H

#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>

/* Public libarchive declarations for the functions in Apple's SDK library. */
struct archive;
struct archive_entry;

struct archive *archive_read_new(void);
int archive_read_free(struct archive *);
int archive_read_support_filter_none(struct archive *);
int archive_read_support_format_7zip(struct archive *);
int archive_read_support_format_rar(struct archive *);
int archive_read_support_format_rar5(struct archive *);
int archive_read_open_memory(struct archive *, const void *, size_t);
int archive_read_next_header(struct archive *, struct archive_entry **);
int archive_read_has_encrypted_entries(struct archive *);
ssize_t archive_read_data(struct archive *, void *, size_t);

const char *archive_entry_pathname_utf8(struct archive_entry *);
const char *archive_entry_pathname(struct archive_entry *);
const char *archive_entry_hardlink(struct archive_entry *);
const char *archive_entry_symlink(struct archive_entry *);
mode_t archive_entry_filetype(struct archive_entry *);
int64_t archive_entry_size(struct archive_entry *);
int archive_entry_size_is_set(struct archive_entry *);
int archive_entry_is_encrypted(struct archive_entry *);

#endif
