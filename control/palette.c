// SPDX-License-Identifier: GPL-3.0-or-later
// A freestanding Win64 helper. Wine keeps SetSysColors overrides for the server session.
__declspec(dllimport) int SetSysColors(int count, const int *indices, const unsigned *colors);
__declspec(dllimport) unsigned GetEnvironmentVariableA(const char *key, char *buf, unsigned size);
__declspec(dllimport) void ExitProcess(unsigned status);

void mainCRTStartup(void) {
    char text[31 * 6 + 1];
    int indices[31], count = 0;
    unsigned colors[31];
    if (GetEnvironmentVariableA("NUX_COLORS", text, sizeof(text)) != sizeof(text) - 1)
        ExitProcess(2);
    for (int i = 0; i < 31; i++) {
        const char *p = text + 6 * i;
        if (*p == '-')
            continue;
        unsigned rgb = 0;
        for (int j = 0; j < 6; j++) {
            unsigned c = p[j];
            if (c >= '0' && c <= '9')
                c -= '0';
            else if (c >= 'a' && c <= 'f')
                c -= 'a' - 10;
            else
                ExitProcess(2);
            rgb = rgb * 16 + c;
        }
        indices[count] = i;
        colors[count++] = (rgb >> 16) | (rgb & 0xff00) | ((rgb & 255) << 16);
    }
    ExitProcess(!count || !SetSysColors(count, indices, colors));
}
