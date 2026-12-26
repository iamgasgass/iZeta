/* Sostituti di iZeta per le parti di libarchive non incluse. */
#include "archive_platform.h"
#include "archive.h"
#include "archive_private.h"
#include "archive_read_private.h"

/* iOS non consente processi esterni: i filtri senza libreria interna non sono disponibili. */
int
__archive_read_program(struct archive_read_filter *self, const char *cmd)
{
	(void)cmd;
	archive_set_error(&self->archive->archive, ARCHIVE_ERRNO_MISC,
	    "External filter programs are not available");
	return (ARCHIVE_FATAL);
}
