#ifndef MOTOLII_COMMUNITY_AVIUTL_AVIUTL_MOD2_PROTO_H_
#define MOTOLII_COMMUNITY_AVIUTL_AVIUTL_MOD2_PROTO_H_
// Binary IPC framing shared by aviutl_mod2.cpp and motolii_mod2_worker.

#include <stdint.h>

enum {
  MOD2_CMD_LOAD = 1,
  MOD2_CMD_CALL = 2,
};

enum {
  MOD2_VAL_NIL = 0,
  MOD2_VAL_BOOL = 1,
  MOD2_VAL_NUMBER = 2,
  MOD2_VAL_STRING = 3,
  MOD2_VAL_DATA = 4,       // Mutable byte buffer (e.g. obj.getpixeldata userdata)
  MOD2_VAL_LIGHTDATA = 5,  // Opaque pointer from push_result_data
  MOD2_VAL_TABLE = 6,
};

enum {
  MOD2_RES_INT = 1,
  MOD2_RES_DOUBLE = 2,
  MOD2_RES_BOOL = 3,
  MOD2_RES_STRING = 4,
  MOD2_RES_DATA = 5,
  MOD2_RES_ARRAY_INT = 6,
  MOD2_RES_ARRAY_DOUBLE = 7,
  MOD2_RES_ARRAY_STRING = 8,
  MOD2_RES_ARRAY_BOOL = 9,
  MOD2_RES_TABLE_INT = 10,
  MOD2_RES_TABLE_DOUBLE = 11,
  MOD2_RES_TABLE_STRING = 12,
  MOD2_RES_TABLE_BOOL = 13,
};

#endif  // MOTOLII_COMMUNITY_AVIUTL_AVIUTL_MOD2_PROTO_H_
