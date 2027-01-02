# SPDX-License-Identifier: GPL-3.0-or-later
# NukeAV v5.1.4 Windows x64 only. handle_open_file8 enters here right after
# select_streams (eax/r14d: video stream, edx/ebx: audio stream, [rbp+0x238]:
# the AVFormatContext of FFmpeg 9.1). MP4 files that Premiere's own importer
# reads are refused with imBadFile, so that Premiere asks that importer next:
# 8-bit 4:2:0 H.264 with AAC-LC or no sound, not fragmented. It hands frames
# to the GPU as 4:2:0 where NukeAV fills BGRA. scripts/nukeav_setup.py holds
# the assembled bytes; tests/nukeav_route.sh compares them.
.intel_syntax noprefix
.section .route,"ax"
.global start
start:
 mov ecx,eax
 and ecx,edx
 cmp ecx,-1
 je refuse
 cmp eax,-1
 je keep
 mov rcx,[rbp+0x238]
 mov r8,[rcx+0x8]
 mov r8,[r8]
 cmp dword ptr [r8],0x2c766f6d   # iformat->name: "mov,mp4,..."
 jne keep
 mov r8,[rcx+0x30]
 mov ecx,[rcx+0x2c]
next:
 mov r9,[r8]
 add r8,8
 mov r10,[r9+0x10]               # codecpar
 mov edx,[r10]
 test edx,edx
 jz video
 cmp edx,1
 jne skip                        # timecode and other data
 cmp dword ptr [r10+0x4],86018   # AAC
 jne keep
 cmp dword ptr [r10+0x40],1      # LC
 jne keep
 jmp samples
video:
 cmp dword ptr [r10+0x4],27      # H.264
 jne keep
 cmp dword ptr [r10+0x2c],0      # yuv420p
 je samples
 cmp dword ptr [r10+0x2c],12     # yuvj420p
 jne keep
samples:
 cmp qword ptr [r9+0x38],0       # nb_frames: none in a fragmented file's header
 jle keep
skip:
 dec ecx
 jnz next
refuse:
 jmp 0x4c1ab
keep:
 jmp 0x4c1f1
