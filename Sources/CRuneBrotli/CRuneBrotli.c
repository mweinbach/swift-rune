#include "CRuneBrotli.h"
#include "Decoder.inc"

int rune_brotli_decode_sized(const uint8_t *input, size_t input_count,
                             uint8_t *output, size_t output_count, size_t *written) {
    if (!written) return 0;
    *written = 0;
    if (!input || !input_count || (output_count && !output)) return 0;
    BrotliDecoderState *state = BrotliDecoderCreateInstance(NULL, NULL, NULL);
    if (!state) return 0;
    size_t available_in = input_count, available_out = output_count;
    BrotliDecoderResult result = BrotliDecoderDecompressStream(
        state, &available_in, &input, &available_out, &output, NULL);
    int status = 0;
    if (result == BROTLI_DECODER_RESULT_NEEDS_MORE_OUTPUT) {
        *written = output_count == SIZE_MAX ? SIZE_MAX : output_count + 1;
        status = 2;
    } else if (result == BROTLI_DECODER_RESULT_SUCCESS
               && available_in == 0 && BrotliDecoderIsFinished(state)) {
        *written = output_count - available_out;
        status = available_out == 0 ? 1 : 2;
    }
    BrotliDecoderDestroyInstance(state);
    return status;
}

int rune_brotli_decode(const uint8_t *input, size_t input_count,
                       uint8_t *output, size_t output_count) {
    size_t written;
    return rune_brotli_decode_sized(input, input_count, output, output_count, &written) == 1;
}
