// Leaks are not the bug class fuzzed here (SPEC §6.2 item 15); ASan/UBSan stay active.
extern "C" int __lsan_is_turned_off() { return 1; }
