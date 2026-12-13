// Fuzzes Shotcut's SRT subtitle import (src/models/subtitles.cpp): the text is
// parsed with Subtitles::readFromSrtString (the same reader readFromSrtFile uses
// for imported .srt files), written back with writeToSrtString, re-parsed, and
// looked up with indexForTime, as the subtitle model does. Stateless per input.
#include <cstdint>
#include <string>

#include "subtitles.h"

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size)
{
    std::string text(reinterpret_cast<const char *>(data), size);
    Subtitles::SubtitleVector items = Subtitles::readFromSrtString(text);
    std::string written;
    if (Subtitles::writeToSrtString(written, items)) {
        Subtitles::SubtitleVector again = Subtitles::readFromSrtString(written);
        (void) again;
    }
    if (!items.empty()) {
        int64_t probe = items[items.size() / 2].start;
        Subtitles::indexForTime(items, probe, 0, 0);
        Subtitles::indexForTime(items, probe + 1, (int) (items.size() / 2), 100);
    }
    return 0;
}
