#pragma once

#include "vphone_hv_t8110_board.h"
#include "vphone_hv_usb.h"

typedef struct t8110_drd t8110_drd_t;

/* Attach before starting vCPUs. Stop transfers before joining mux workers,
 * then release the controller with its owning board. */
bool vphone_t8110_board_attach_usb(vphone_t8110_board_t *board, vphone_usb_t *usb);
void vphone_t8110_board_stop_usb(vphone_t8110_board_t *board);
t8110_drd_t *t8110_drd_create(vphone_t8110_board_t *board, vphone_usb_t *usb);
void t8110_drd_stop(t8110_drd_t *drd);
void t8110_drd_cold_reset(t8110_drd_t *drd);
void t8110_usb_dart_reset(vphone_t8110_board_t *board);
/* The DRD serializes DMA and line updates. Return pending wake callbacks
 * to the controller so a callback can safely re-enter board MMIO. */
void t8110_usb_set_irq(vphone_t8110_board_t *board, unsigned irq, bool high,
                       vphone_t8110_irq_wake_t *wake);
bool t8110_usb_dma_transfer(vphone_t8110_board_t *board, uint64_t iova, void *dst,
                            const void *src, size_t len, vphone_t8110_irq_wake_t *wake);
void t8110_drd_destroy(t8110_drd_t *drd);
bool t8110_drd_read(t8110_drd_t *drd, uint32_t offset, uint32_t width, uint64_t *value);
bool t8110_drd_write(t8110_drd_t *drd, uint32_t offset, uint32_t width, uint64_t value);
