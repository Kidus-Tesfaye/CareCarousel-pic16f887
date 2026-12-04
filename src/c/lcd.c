/*
 * lcd.c - 16x2 HD44780 LCD in 4-bit mode
 *
 * Wiring: RS = RE0, E = RE1, D4-D7 = RD4-RD7 (RW tied to GND: write only).
 * Each byte goes as two 4-bit halves, high half first, each latched by a
 * pulse on E. RS = 0 sends an instruction, RS = 1 a character.
 * A half is written to PORTD in one go with RD0-RD3 = 0, so the keypad
 * row latches stay 0.
 */
#include "carecarousel.h"

/* One 4-bit half (in bits 7-4) and its E pulse. A macro, not a
   function, to keep the hardware stack shallow. */
#define LCD_NIBBLE(n)  do { PORTD = (uint8_t)((n) & 0xF0); LCD_E = 1; \
                            NOP(); NOP(); LCD_E = 0; } while (0)

void lcd_cmd(uint8_t c)             /* an instruction: 2 ms (clear and home */
{                                   /*   need 1.6 ms) */
    LCD_RS = 0;
    LCD_NIBBLE(c);
    LCD_NIBBLE(c << 4);
    __delay_ms(2);
}

void lcd_data(char c)               /* a character: about 40 us */
{
    LCD_RS = 1;
    LCD_NIBBLE(c);
    LCD_NIBBLE(c << 4);
    __delay_us(50);
}

void lcd_begin(void)
{
    LCD_E = 0;
    LCD_RS = 0;
    __delay_ms(20);                 /* wait 20 ms after power-up */
    LCD_NIBBLE(0x30);               /* 0x3 three times: 8-bit mode, */
    __delay_us(4500);               /* whatever state the LCD was in */
    LCD_NIBBLE(0x30);
    __delay_us(150);
    LCD_NIBBLE(0x30);
    __delay_us(150);
    LCD_NIBBLE(0x20);               /* 0x2: 4-bit interface from now on */
    __delay_us(150);
    lcd_cmd(0x28);                  /* 2 lines, 4-bit, 5x8 dots */
    lcd_cmd(0x08);                  /* display off */
    lcd_cmd(0x01);                  /* clear */
    lcd_cmd(0x0C);                  /* display on, no cursor */
    lcd_cmd(0x06);                  /* move right after each character */
}

void lcd_text(const char *s)        /* no padding */
{
    while (*s)
        lcd_data(*s++);
}

/* A whole line: the text, then spaces up to 16 characters */
void lcd_line(uint8_t line, const char *s)
{
    uint8_t n = 16;

    lcd_goto(line, 0);
    while (*s && n) {
        lcd_data(*s++);
        n--;
    }
    while (n--)
        lcd_data(' ');
}

void lcd_show(const char *line1, const char *line2)
{
    lcd_line(1, line1);
    lcd_line(2, line2);
}

void lcd_2dig(uint8_t v)            /* 0-99 as two digits */
{
    uint8_t tens = 0;

    if (v > 99)
        v = 99;
    while (v >= 10) { v -= 10; tens++; }
    lcd_data((char)('0' + tens));
    lcd_data((char)('0' + v));
}

void lcd_dose_time(void)            /* "08:00" */
{
    lcd_2dig(dose_h);
    lcd_data(':');
    lcd_2dig(dose_m);
}
