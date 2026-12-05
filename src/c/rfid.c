/*
 * rfid.c - MFRC522 RFID reader (RFID-RC522 board, 3.3 V)
 *
 * The reader talks SPI. The PIC's own SPI clock pin (RC3) drives the
 * stepper, so this file "bit-bangs" SPI: the program sets each data bit
 * on MOSI, raises and lowers the clock line itself, and reads MISO.
 *   chip select (the board's SDA pin) = RE2, SCK = RA6, MOSI = RA7
 *   (both through 2.2k/3.3k dividers), MISO = RA3 (a TTL input reads
 *   3.3 V as 1).
 *
 * Not used in the simulation build (SimulIDE has no RFID reader).
 */
#include "carecarousel.h"

#if !SIM_CARDS

/* MFRC522 register addresses */
#define RC_COMMAND   0x01
#define RC_COMIRQ    0x04
#define RC_ERROR     0x06
#define RC_FIFODATA  0x09
#define RC_FIFOLVL   0x0A
#define RC_BITFRAME  0x0D
#define RC_MODE      0x11
#define RC_TXCTRL    0x14
#define RC_TXASK     0x15
#define RC_TMODE     0x2A
#define RC_TPRESC    0x2B
#define RC_TRELH     0x2C
#define RC_TRELL     0x2D
#define RC_VERSION   0x37

/* Send one byte and receive one byte at the same time (SPI mode 0, most
   significant bit first): data changes while the clock is low and is
   read when the clock goes high. */
static uint8_t spi_xfer(uint8_t out)
{
    uint8_t in = 0;

    for (uint8_t bit = 0; bit < 8; bit++) {
        RC_MOSI = (out & 0x80) ? 1 : 0; /* top bit out */
        RC_SCK = 1;                     /* clock up: both sides read */
        in = (uint8_t)(in << 1);
        if (RC_MISO)
            in |= 1;
        out = (uint8_t)(out << 1);
        RC_SCK = 0;                     /* clock down: both sides change */
    }
    return in;
}

/* Address byte: bit 7 = 1 to read, bits 6-1 = register, bit 0 = 0 */
static void rc_write(uint8_t reg, uint8_t value)
{
    RC_NSS = 0;
    spi_xfer((uint8_t)((reg << 1) & 0x7E));
    spi_xfer(value);
    RC_NSS = 1;
}

static uint8_t rc_read(uint8_t reg)
{
    RC_NSS = 0;
    spi_xfer((uint8_t)((reg << 1) | 0x80));
    uint8_t value = spi_xfer(0);
    RC_NSS = 1;
    return value;
}

void rfid_init(void)
{
    rc_write(RC_COMMAND, 0x0F);     /* soft reset */
    __delay_ms(20);
    __delay_ms(20);
    rc_write(RC_TMODE, 0x80);       /* timer starts after each transmission */
    rc_write(RC_TPRESC, 0xA9);      /* 13.56 MHz / 339 = 40 kHz: 25 us */
    rc_write(RC_TRELH, 0x00);
    rc_write(RC_TRELL, 0xC8);       /* 200 x 25 us = 5 ms answer timeout */
    rc_write(RC_TXASK, 0x40);       /* 100 % ASK modulation */
    rc_write(RC_MODE, 0x3D);        /* CRC preset 6363h */
    rc_write(RC_TXCTRL, rc_read(RC_TXCTRL) | 0x03);  /* antenna on */

    log_text("RFID,");              /* RFID,91 or 92 = a genuine chip; */
    uint8_t v = rc_read(RC_VERSION);/* 00 or FF = no answer */
    tx_ch(hex_digit(v >> 4));
    tx_ch(hex_digit(v));
    log_end();
}

/* Transceive the FIFO and wait for the answer: true when a card answered */
static bool rc_run(void)
{
    rc_write(RC_COMMAND, 0x0C);     /* Transceive */
    rc_write(RC_BITFRAME, rc_read(RC_BITFRAME) | 0x80);  /* StartSend */
    for (uint8_t wait = 40; wait; wait--) {   /* backstop: about 12 ms */
        uint8_t irq = rc_read(RC_COMIRQ);
        if (irq & 0x30)             /* RxIRq or IdleIRq: finished */
            return (rc_read(RC_ERROR) & 0x13) == 0;  /* no overflow,
                                       parity or protocol error */
        if (irq & 0x01)             /* TimerIRq: nobody answered */
            return false;
    }
    return false;
}

/* Is a card there? If so, its 4-byte UID goes into uid[] */
bool rfid_read_uid(void)
{
    rc_write(RC_COMMAND, 0x00);     /* REQA (7 bits): is a card there? */
    rc_write(RC_COMIRQ, 0x7F);
    rc_write(RC_FIFOLVL, 0x80);
    rc_write(RC_FIFODATA, 0x26);
    rc_write(RC_BITFRAME, 0x07);
    if (!rc_run())
        return false;
    rc_write(RC_COMMAND, 0x00);     /* anticollision, cascade level 1 */
    rc_write(RC_COMIRQ, 0x7F);
    rc_write(RC_FIFOLVL, 0x80);
    rc_write(RC_FIFODATA, 0x93);
    rc_write(RC_FIFODATA, 0x20);
    rc_write(RC_BITFRAME, 0x00);
    if (!rc_run())
        return false;
    if (rc_read(RC_FIFOLVL) != 5)   /* expect UID0-UID3 + check byte */
        return false;
    for (uint8_t i = 0; i < 5; i++)
        uid[i] = rc_read(RC_FIFODATA);
    if (uid[0] == 0x88)             /* cascade tag: a 7-byte UID card */
        return false;
    /* the check byte must be the XOR of the four UID bytes */
    return (uint8_t)(uid[0] ^ uid[1] ^ uid[2] ^ uid[3]) == uid[4];
}

#endif
