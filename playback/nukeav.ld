GetModuleHandleA = 0x1bf4260;
LoadLibraryExA = 0x1bf40f0;
GetProcAddress = 0x1bf40e8;
SECTIONS {
 .hint 0x1bf21b0 : { *(.hint) }
 .text 0x1bf3b30 : { *(.text) }
 /DISCARD/ : { *(*) }
}
