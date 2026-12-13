// Fuzzes Shotcut's MLT resource-string handling (src/util_resource.cpp): Util::baseName,
// Util::removeQueryString, Util::softwareDecodeResource and Util::hasDriveLetter, which
// Shotcut applies to producer resource strings read from .mlt project files (format
// prefixes, escaped "\?" / "%5C?" query delimiters, Windows extended paths). Stateless.
#include <cstdint>

#include <QString>

#include "util.h"

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    const QString s = QString::fromUtf8(reinterpret_cast<const char *>(data), (qsizetype) size);
    const QString noQuery = Util::removeQueryString(s);
    Util::baseName(s, true);
    Util::baseName(s, false);
    const QString sw = Util::softwareDecodeResource(s);
    // softwareDecodeResource is idempotent once hwaccel= is present.
    if (Util::softwareDecodeResource(sw) != sw)
        __builtin_trap();
    Util::removeQueryString(sw);
    Util::hasDriveLetter(noQuery);
    return 0;
}
