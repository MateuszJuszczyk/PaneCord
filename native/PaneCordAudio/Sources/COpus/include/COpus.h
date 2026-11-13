#ifndef PANECORD_COPUS_H
#define PANECORD_COPUS_H
#include "../../../../../build/opus-native/install/include/opus/opus.h"
int pc_opus_encoder_reset(OpusEncoder *encoder);
int pc_opus_decoder_reset(OpusDecoder *decoder);
#endif
