#ifndef DWGBRIDGE_H
#define DWGBRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// A drawing that does not fit any of these is `DWG_TOO_LARGE`, with two exceptions. The sections with
// solid bodies, the summary and the template are left out if they do not fit: nothing of them is drawn,
// but the template says whether an old drawing without units is metric. And files before 2004 are not
// compressed: for them `max_section_bytes` does not count, and for those before R13
// `max_decompressed_bytes` is the size of the file.
//
// The heap never gets over `max_memory_bytes`, whatever is in the file. The process takes about half as much
// again, and the DXF text. A conversion stops in good order at 80 % of it, if it can. If one step wants more
// than all of it, or the time is over, the conversion is abandoned: the answer comes at once, but the threads
// of the conversion, which sleep from then on, and its memory stay until the process ends. That counts as at
// least 8 MB.
//
// `max_memory_bytes` is for all that is abandoned too: a later call gets what is left of it, and is
// `DWG_TOO_LARGE` at once if that is less than 8 MB and the size of the file. So a process with
// `dwg_abandoned_bytes()` over zero still works, but should end when it can. Conversions at the same time
// have a limit each.
typedef struct {
    uint64_t max_output_bytes;        // of the DXF text
    uint64_t max_decompressed_bytes;  // of all sections of the file together
    uint64_t max_section_bytes;       // of one section, decompressed
    uint64_t max_mesh_faces;          // of one mesh
    uint64_t max_mesh_face_indices;   // of one mesh
    uint64_t max_memory_bytes;        // on the heap: the drawing and all work on it, without the DXF text
    uint32_t max_milliseconds;        // until the answer; 0 for no limit
    bool failsafe;                    // read what can be read of a damaged file
} DwgLimits;

// Give it to `dwg_output_free` after a call that returned `DWG_OK`. After any other status it is all
// zeros and there is nothing to free.
typedef struct {
    uint8_t *data;
    size_t len;
    size_t capacity;
    uint64_t entities;         // in the DXF: model space, sheets and blocks
    uint64_t skipped_records;  // records of any kind that are lost, and entities that are not in the DXF;
                               // at least 1 if something is lost and it is not known how much
    uint64_t dropped_objects;  // objects that show nothing, removed because they cannot be written
} DwgOutput;

enum {
    DWG_OK = 0,
    DWG_WRONG_FORMAT = 1,
    DWG_UNSUPPORTED_VERSION = 2,
    DWG_ENCRYPTED = 3,
    DWG_DAMAGED = 4,    // also if `limits`, `out` or the data is NULL
    DWG_TOO_LARGE = 5
};

// The text of a DXF file with the drawing from a DWG file. `data` is only read during the call.
// Without `failsafe` a drawing that is known to be incomplete is `DWG_DAMAGED`.
int32_t dwg_to_dxf(const uint8_t *data, size_t len, const DwgLimits *limits, DwgOutput *out);

// The picture saved in a DWG file: a BMP file or a PNG file, of 16 MB at most. The counts are zero.
// `DWG_DAMAGED` if there is none. The drawing itself may be damaged, encrypted or of an unsupported version.
int32_t dwg_preview(const uint8_t *data, size_t len, DwgOutput *out);

// What abandoned conversions of this process hold, with their DXF texts.
uint64_t dwg_abandoned_bytes(void);

// Frees the bytes and sets everything to zero, so a second call does nothing.
void dwg_output_free(DwgOutput *out);

#ifdef __cplusplus
}
#endif

#endif
