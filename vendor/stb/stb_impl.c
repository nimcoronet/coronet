/* Compiles the stb single-header implementations used by NimBase thumbnails.
   Sources: https://github.com/nothings/stb (stb_image v2.34, stb_image_write v1.19)
            https://github.com/nothings/stb_image_resize (stb_image_resize2 v2.51)
   All public domain / MIT (dual licensed), see the end of each header. */
#define STBI_NO_STDIO_DEPRECATION
#define STB_IMAGE_IMPLEMENTATION
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#include "stb_image.h"

#define STB_IMAGE_WRITE_IMPLEMENTATION
#define STBI_WRITE_NO_STDIO
#include "stb_image_write.h"

#define STB_IMAGE_RESIZE_IMPLEMENTATION
#include "stb_image_resize2.h"
