// Fuzzes SpatialMedia::injectSpherical (src/spatialmedia): the MP4 box parser
// (Mpeg4Container/Container/Box/SA3DBox load), spherical metadata injection and
// the rewrite (stco/co64 offset fix-up, save). This is the code path Shotcut runs
// on a user's exported/opened media file. injectSpherical takes file paths, so
// each input is written to a private temp file; the output goes to a second temp
// file. Both are removed after every input, so no state is kept between inputs.
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <unistd.h>

#include "spatialmedia.h"

static std::string tmpTemplate(const char *name)
{
    const char *dir = getenv("TMPDIR");
    if (!dir || !*dir)
        dir = "/tmp";
    return std::string(dir) + "/" + name + "XXXXXX";
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    std::string in = tmpTemplate("smin");
    std::string out = tmpTemplate("smout");
    int fdIn = mkstemp(&in[0]);
    if (fdIn < 0)
        return 0;
    int fdOut = mkstemp(&out[0]);
    if (fdOut < 0) {
        close(fdIn);
        unlink(in.c_str());
        return 0;
    }
    close(fdOut);
    size_t off = 0;
    while (off < size) {
        ssize_t n = write(fdIn, data + off, size - off);
        if (n <= 0)
            break;
        off += (size_t) n;
    }
    close(fdIn);
    SpatialMedia::injectSpherical(in, out);
    unlink(in.c_str());
    unlink(out.c_str());
    return 0;
}
