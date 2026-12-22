#ifndef VCORE_PROTOCOL_CJ_BOOL_H
#define VCORE_PROTOCOL_CJ_BOOL_H

// cJSON.c defines the true/false macros as ((cJSON_bool)1) and so on. V's closure code writes '#if false', and
// that expression is invalid in the preprocessor. The macros are replaced here with plain integers; the values are the same. cJSON is not touched.
#undef true
#define true 1
#undef false
#define false 0

#endif
