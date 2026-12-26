#include "../vphone_hv.h"
#include "../vphone_hv_mmio_access.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int main(void) {
    vphone_mmio_access_t load = vphone_mmio_access((1ULL << 24) | (1ULL << 21) | (13ULL << 16));
    assert(load.valid && load.width == 1 && !load.store && load.reg == 13);
    assert(vphone_mmio_load_result(load, 0x380) == 0xffffff80ULL);
    load.sf = true;
    assert(vphone_mmio_load_result(load, 0x380) == 0xffffffffffffff80ULL);
    vphone_mmio_access_t store = vphone_mmio_access((1ULL << 24) | (3ULL << 22) | (31ULL << 16) | (1ULL << 6));
    assert(store.valid && store.store && store.reg == 31 && store.width == 8);
    assert(!vphone_mmio_access(0).valid);
    /* One template at the root and one on a child. */
    uint8_t input[96] = {[0] = 1, [4] = 1, [8] = 'a', [40] = 4, [43] = 0x80, [44] = 19,
                         [48] = 1, [56] = 'b', [88] = 3, [91] = 0x80, [92] = 31};
    vphone_dt_node_t *tree = vphone_dt_parse(input, sizeof(input));
    assert(tree);
    bool flag = false;
    assert(!strcmp("a", vphone_dt_prop_name_at(tree, 0, &flag)) && flag);
    assert(!strcmp("b", vphone_dt_prop_name_at(vphone_dt_child_at(tree, 0), 0, NULL)));
    assert(!vphone_dt_prop_name_at(tree, 1, &flag));
    assert(!vphone_dt_prop_name_at(NULL, 0, &flag));
    uint8_t out[sizeof(input)];
    assert(vphone_dt_serialize_template(tree, NULL) == sizeof(input));
    assert(vphone_dt_serialize_template(tree, out) == sizeof(input));
    assert(!memcmp(input, out, sizeof(input)));
    /* The existing boot path consumes the template bits. */
    assert(vphone_dt_serialize(tree, out) == sizeof(input));
    input[43] = input[91] = 0;
    assert(!memcmp(input, out, sizeof(input)));
    vphone_dt_set_prop(tree, "a", "abc", 4);
    assert(!strcmp("a", vphone_dt_prop_name_at(tree, 0, &flag)) && !flag);
    vphone_dt_free(tree);
    assert(!vphone_dt_parse(input, sizeof(input) - 1));
    /* Reject impossible counts before allocating any arrays. */
    uint32_t bad[2] = {UINT32_MAX, UINT32_MAX};
    assert(!vphone_dt_parse((const uint8_t *)bad, sizeof(bad)));
    size_t count = 0;
    uint8_t *raw = vphone_fw_decode_raw_or_im4p(input, sizeof(input), &count);
    assert(raw && raw != input && count == sizeof(input) && !memcmp(raw, input, count));
    free(raw);
    puts("Device tree template and boot serialization passed");
}
