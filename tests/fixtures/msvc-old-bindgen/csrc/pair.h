#pragma once

/* Declared before its definition, as ffmpeg's AVFilterLink is. */
typedef struct pair pair;

struct pair {
    int first;
    long long second;
};
