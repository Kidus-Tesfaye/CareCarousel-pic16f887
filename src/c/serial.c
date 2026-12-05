/*
 * serial.c - the PC link: received lines and the checksummed log
 *
 * Receiving: the interrupt puts each byte into a 16-byte ring buffer.
 * rx_poll() takes one byte per pass of the main loop and collects a line;
 * CR or LF ends it, and the line goes to do_command() (commands.c).
 *
 * Sending: every log line ends in *hh, the XOR of all its characters
 * written in hex, so the PC can spot a corrupted line, e.g.
 *     DISP,MON,0807,3,3*4C
 */
#include "carecarousel.h"

#define LINE_MAX 20

static uint8_t line[LINE_MAX];      /* the line being received */
static uint8_t line_len;
static uint8_t csum;                /* XOR of the log line so far */

/* Wait for room in the transmitter, then send */
#define UART_PUT(c)  do { while (!PIR1bits.TXIF) continue; TXREG = (c); } while (0)

void rx_poll(void)
{
    if (rx_tail == rx_head)
        return;                     /* nothing new */
    uint8_t c = rx_buf[rx_tail];    /* take one byte from the ring */
    rx_tail = (uint8_t)((rx_tail + 1) & 0x0F);

    if (c == '\r' || c == '\n') {   /* CR or LF ends the line */
        if (line_len) {             /* (ignore the LF after a CR) */
            do_command(line, line_len);
            line_len = 0;
        }
        return;
    }
    if (c >= 'a' && c <= 'z')       /* lower case -> upper case */
        c -= 'a' - 'A';
    if (line_len < LINE_MAX)        /* keep at most 20 characters */
        line[line_len++] = c;
}

/* Send a character and add it to the checksum */
void tx_ch(char c)
{
    csum ^= (uint8_t)c;
    UART_PUT(c);
}

void tx_text(const char *s)
{
    while (*s)
        tx_ch(*s++);
}

/* 0-255 in decimal, no leading zeros. Repeated subtraction instead of
   "/" and "%": the PIC has no divide instruction. */
void tx_num(uint8_t v)
{
    uint8_t hundreds = 0, tens = 0;

    while (v >= 100) { v -= 100; hundreds++; }
    while (v >= 10)  { v -= 10;  tens++; }
    if (hundreds)
        tx_ch((char)('0' + hundreds));
    if (hundreds || tens)
        tx_ch((char)('0' + tens));
    tx_ch((char)('0' + v));
}

/* 0-99 as two digits. Written out in full, with no calls, because every
   timestamped log line passes through here and the PIC16's hardware
   stack is only 8 levels deep. */
void tx_2dig(uint8_t v)
{
    uint8_t tens = '0';

    while (v >= 10) { v -= 10; tens++; }
    csum ^= tens;
    UART_PUT(tens);
    v += '0';
    csum ^= v;
    UART_PUT(v);
}

/* Low 4 bits of v as a hex digit '0'-'9', 'A'-'F' */
char hex_digit(uint8_t v)
{
    v &= 0x0F;
    return (char)(v < 10 ? '0' + v : 'A' - 10 + v);
}

/* Start a log line */
void log_text(const char *s)
{
    csum = 0;
    while (*s)
        tx_ch(*s++);
}

/* Add ",MON,0741": the weekday and the time */
void log_dt(void)
{
    static const char DAYS[] = "MONTUEWEDTHUFRISATSUN";
    uint8_t i = (uint8_t)(day + day + day);     /* 3 letters per day */

    tx_ch(',');
    tx_ch(DAYS[i]);
    tx_ch(DAYS[i + 1]);
    tx_ch(DAYS[i + 2]);
    tx_ch(',');
    tx_2dig(hour);
    tx_2dig(minute);
}

/* End the line: *hh, CR, LF */
void log_end(void)
{
    UART_PUT('*');
    UART_PUT(hex_digit(csum >> 4));
    UART_PUT(hex_digit(csum));
    UART_PUT('\r');
    UART_PUT('\n');
}

/* A whole line with a time stamp: "<text>,MON,0741*hh" */
void log_event(const char *s)
{
    log_text(s);
    log_dt();
    log_end();
}
