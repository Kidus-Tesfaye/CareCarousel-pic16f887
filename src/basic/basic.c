/*
 * basic.c - CareCarousel, step 10: change the PIN
 *
 * There is no clock chip and no PC link, so the PIC doesn't know the time
 * of day. It counts minutes from when it is switched on instead: the first
 * dose comes FIRST_MIN minutes after the refill (the caretaker can change
 * that with menu 4), then one every EVERY_MIN minutes (demo: 2) until the
 * carousel is empty.
 *
 * The user:
 *   1. Between doses the LCD counts down and shows the storage
 *      temperature: NEXT DOSE IN / 01:45 25C LEFT 5.
 *   2. When a dose is due the LCD says TAP YOUR CARD and the green LED
 *      blinks, for WINDOW_MIN minutes (the dose window).
 *   3. The user taps their card. Only a registered card works; any other
 *      card gets UNKNOWN CARD. Outside a window: NOT YET (with the time
 *      left), or DOSE ALREADY TAKEN.
 *   4. The stepper turns the carousel one compartment (1/6 turn). The
 *      IR sensor sits at the bottom, where the pills land: it only checks
 *      that something fell (it doesn't count).
 *   5. The LCD says TAKE YOUR PILLS / PILLS DISPENSED. If nothing passed
 *      the sensor: NO PILLS SEEN, and the red LED stays on until the
 *      caretaker logs in.
 *   The carousel has 6 compartments: the blank one and 5 for pills, so a
 *   refill gives 5 doses. There is no home switch: the PIC remembers which
 *   compartment is over the drop hole (kept in the EEPROM, so it survives
 *   switching off) and always turns the same way (anticlockwise), exactly
 *   1/6 turn per dose.
 *   No tap within a window: DOSE MISSED, and the red LED stays on until
 *   the caretaker logs in. The red LED also means: no pills seen, or the
 *   carousel needs a refill.
 *
 * HELP: holding the big button (RB0) for 2 s calls for help: the LCD says
 * HELP CALLED / CARER COMING and the red LED blinks fast until the
 * caretaker logs in. A short press shows how to call for help. A dose
 * that is due still comes first on the screen.
 *
 * Temperature: a DHT11 on RA0 is read every 5 s. At 30 C or more the LCD
 * says MEDS TOO HOT, at 15 C or less MEDS TOO COLD, and the red LED stays
 * on until the temperature is back in range. If the DHT11 doesn't answer
 * 3 times in a row: TEMP SENSOR NOT ANSWERING once, and --C on the screen.
 *
 * The caretaker uses the keypad, not a card: typing the PIN (at first
 * 1234, then #) opens the menu (1ADD 2CLR 3FILL / 4TIM 5TST 6PIN D):
 *   1  register a new card (tap it on the reader)
 *   2  remove every registered card
 *   3  refill: the carousel turns on (anticlockwise) until the blank
 *      compartment is over the drop hole again (pills still left fall
 *      into the cup), the caretaker loads compartments 1-5 in order and
 *      presses #. 5 doses are then ready.
 *   4  first dose in how many minutes from now (1-99, then #); the next
 *      ones follow every EVERY_MIN minutes
 *   5  sensor test: shows the IR sensor live and the compartment over
 *      the hole (SLOT 0 = the blank), and
 *      reads the DHT11 every 2 s: 25C OK, NO REPLY (nothing answers on
 *      RA0), LINE LOW (RA0 held low), BAD BITS or BAD SUM (garbled)
 *   6  change the PIN: the new one twice (4 digits, #). It is kept in the
 *      EEPROM; programming the PIC erases it, and the PIN is 1234 again.
 *   D  done
 * The screen says REFILL NEEDED until the caretaker refills. The
 * countdown waits while the carousel is empty.
 * After programming the PIC (which erases the EEPROM) it assumes the blank
 * compartment is over the hole: turn the carousel there by hand first.
 *
 * Timer2 interrupts every 10 ms and counts the seconds, so the countdown
 * keeps going while the program waits (motor moves, messages, the menu).
 * Registered cards, the PIN, the compartment over the hole and the doses
 * left are kept in the data EEPROM; the schedule is not (after power-on
 * the first dose comes FIRST_MIN minutes later).
 *
 * Lid: a servo on RC4 holds the lid shut. It locks at power-on, unlocks
 * when the caretaker logs in with the PIN, and locks again when they
 * press D (or after 30 s without a key). There is no lid switch: shut the
 * lid before pressing D. Tune SRV_LOCK and SRV_UNLOCK on the real latch.
 * There is no reset button: pin 1 (MCLR) is not used as a reset.
 *
 * Same pins as the full version (src/c/), so the same breadboard works:
 *   RFID reader: chip select RE2, SCK RA6, MOSI RA7, MISO RA3
 *   stepper (ULN2003 IN1-IN4): RC0-RC3     IR sensor: RA4 (0 = pill)
 *   DHT11 data: RA0 (10k pull-up)         (no home switch: RB5 unused)
 *   LCD: RS RE0, E RE1, D4-D7 RD4-RD7      LEDs: green RA1, red RA2
 *   keypad: rows RD0-RD3, columns RB1-RB4 (PORTB pull-ups)
 *   PC log (optional, not needed): RC6 TX, 9600 baud 8N1
 *
 * Simulation build (-DSIM_CARDS=1): SimulIDE has no RFID reader, so a
 * short press of the big button (RB0, SW2) stands in for a card tap, counted
 * when it is let go (the same card every time, ID DE AD BE 01); holding it
 * 2 s is HELP, as on the board. The simulation has no DHT11, so
 * it shows --C and gives no temperature alerts.
 *
 * PIC16F887 on its 4 MHz internal oscillator, MPLAB XC8.
 */
#include <xc.h>
#include <stdint.h>
#include <stdbool.h>

#pragma config FOSC = INTRC_NOCLKOUT /* internal oscillator; RA6/RA7 are I/O */
#pragma config WDTE = OFF       /* no watchdog in this basic version */
#pragma config PWRTE = ON
#pragma config MCLRE = OFF      /* no reset button: pin 1 is a plain input,
                                   so nothing needs to hold it at +5 V
                                   (the PICkit still programs through it) */
#pragma config CP = OFF
#pragma config CPD = OFF
#pragma config BOREN = ON
#pragma config IESO = OFF
#pragma config FCMEN = OFF
#pragma config LVP = OFF
#pragma config BOR4V = BOR21V   /* reset below 2.1 V, not 4.0 V: the servo
                                   shares the 5 V rail and can dip it */
#pragma config WRT = OFF

#define _XTAL_FREQ 4000000UL

#ifndef SIM_CARDS
#define SIM_CARDS 0     /* 1 = simulation build: the big button is the card */
#endif

/* ------------------------------------------------------------- pins */
#define LED_G       PORTAbits.RA1   /* green: blinks while a dose is due */
#define LED_R       PORTAbits.RA2   /* red: missed, no pills seen, or empty */
#define RC_MISO     PORTAbits.RA3
#define IR_IN       PORTAbits.RA4   /* 0 = a pill is in the beam */
#define DHT_PIN     PORTAbits.RA0   /* DHT11 data (10k pull-up to +5 V) */
#define DHT_TRIS    TRISAbits.TRISA0
#define RC_SCK      PORTAbits.RA6
#define RC_MOSI     PORTAbits.RA7
#define BUTTON      PORTBbits.RB0   /* big button, 0 = pressed */
#define LCD_RS      PORTEbits.RE0
#define LCD_E       PORTEbits.RE1
#define RC_NSS      PORTEbits.RE2
#define SERVO       PORTCbits.RC4   /* servo signal: the lid latch */


/* -------------------------------------------------------- settings */
#define COMPARTMENTS 6      /* in the carousel: 5 for pills + the blank */
#define TURN_STEPS  4096u   /* half-steps in one full turn of the carousel */
#define CCW         1       /* 1 = anticlockwise; if it turns clockwise, make it 0 */
#define DOSES       (COMPARTMENTS - 1)  /* compartments 1-5 hold pills; 0 is the blank */
#define WATCH_MS    3000u   /* after the move, wait this long for the pills to land */
#define SRV_LOCK    2000    /* servo pulse, us: lid locked */
#define SRV_UNLOCK  2500    /* servo pulse, us: lid free, opens to the left (500 us = about 45 deg; 2500 is the servo end) */
#define HELP_HOLD   20      /* hold the big button 20 x 100 ms = 2 s for HELP */
#define MAX_CARDS   4       /* registered user cards */
#define E_CARDS     0x10    /* EEPROM: 4 entries x 5 bytes (1 = in use, 4 ID bytes) */
#define E_PIN       0x01    /* EEPROM: the PIN, 4 digits (0x01-0x04) ... */
#define E_PIN_OK    0x05    /* ... valid when this byte is 0xA5 */
#define E_POS       0x06    /* EEPROM: compartment over the hole, 0-5 */
#define E_DOSES     0x07    /* EEPROM: doses left, 0-5 */
#define FIRST_MIN   1       /* first dose this many minutes after the refill */
#define EVERY_MIN   2       /* then a dose every 2 minutes (demo; 1-99) */
#define WINDOW_MIN  2       /* each dose window, minutes (at most EVERY_MIN) */
#define TEMP_SECS   5       /* a temperature reading every 5 s */
#define HEAT_C      30      /* too hot at 30 C or more (messages say 30) */
#define COLD_C      15      /* too cold at 15 C or less (messages say 15) */

static uint8_t doses_left;          /* 0 until the caretaker refills */
static uint8_t pos;                 /* compartment over the hole: 0 = the blank */
static uint8_t uid[5];              /* the card just read: 4 ID bytes + check */
static bool alert;                  /* red LED until the caretaker logs in */
static bool help;                   /* HELP called: until the caretaker logs in */
static bool help_press;             /* this button press already called HELP */
static uint8_t temp_c;              /* storage temperature, whole degrees C */
static bool temp_ok;                /* temp_c holds a good DHT11 reading */
#if !SIM_CARDS
static bool heat, cold;             /* too hot / too cold now (red LED) */
#endif

/* The schedule, in seconds. to_next counts down to the next dose; while a
   dose is due, win_left counts down to the end of its window. The
   countdown waits while the carousel is empty. */
static uint16_t to_next = FIRST_MIN * 60u;
static uint16_t win_left;           /* not 0: a dose is due now */
static bool taken;                  /* the last dose was taken */
static uint8_t missed;              /* windows over with no tap, not yet shown */

/* ==================================================== the clock tick
   Timer2 interrupts every 10 ms. The interrupt only counts; the main
   loop uses the whole seconds (count_seconds). */
static volatile uint8_t ticks;      /* 10 ms steps, 0-99 */
static volatile uint8_t new_secs;   /* seconds the main loop hasn't counted */

void __interrupt() isr(void)
{
    if (PIR1bits.TMR2IF) {
        PIR1bits.TMR2IF = 0;
        if (++ticks >= 100) {
            ticks = 0;
            new_secs++;
        }
    }
}

/* Run the schedule for the seconds that have passed.
   Returns true if at least one second passed (the countdown changed). */
static bool count_seconds(void)
{
    di();
    uint8_t s = new_secs;
    new_secs = 0;
    ei();
    bool any = s != 0;
    while (s--) {
        if (win_left && --win_left == 0)
            missed++;               /* the window ended with no tap */
        if (doses_left == 0)        /* empty: the countdown waits */
            continue;
        if (--to_next == 0) {       /* a dose is due: open its window */
            to_next = EVERY_MIN * 60u;
            win_left = WINDOW_MIN * 60u;
            taken = false;
        }
    }
    return any;
}

/* =================================================== PC log (optional) */
static void tx(char c)
{
    while (!PIR1bits.TXIF)
        continue;
    TXREG = c;
}

static void tx_text(const char *s)
{
    while (*s)
        tx(*s++);
}

static void tx_num(uint8_t v)       /* 0-99, no leading zero */
{
    if (v >= 10)
        tx((char)('0' + v / 10));
    tx((char)('0' + v % 10));
}

static void tx_end(void)
{
    tx('\r');
    tx('\n');
}

/* ========================================================= LCD 16x2
   4-bit mode: each byte goes as two halves, high half first, each
   latched by a pulse on E. RS = 0: instruction, RS = 1: character.
   LCD_NIBBLE is a macro, not a function, to keep the call stack short. */
#define LCD_NIBBLE(n)  do { PORTD = (uint8_t)((n) & 0xF0); LCD_E = 1; \
                            NOP(); NOP(); LCD_E = 0; } while (0)

static void lcd_cmd(uint8_t c)
{
    LCD_RS = 0;
    LCD_NIBBLE(c);
    LCD_NIBBLE((uint8_t)(c << 4));
    __delay_ms(2);
}

static void lcd_data(char c)
{
    LCD_RS = 1;
    LCD_NIBBLE((uint8_t)c);
    LCD_NIBBLE((uint8_t)(c << 4));
    __delay_us(50);
}

/* Start-up, as in the HD44780 datasheet. The LCD needs time after power-on
   before it listens, and it may be in any state (8-bit or halfway through
   a 4-bit byte), so it is put into 8-bit mode three times first, then
   switched to 4-bit. */
static void lcd_begin(void)
{
    LCD_E = 0;
    LCD_RS = 0;
    __delay_ms(100);                /* LCD power-up (datasheet: 40 ms or more) */
    LCD_NIBBLE(0x30);               /* 8-bit mode three times, then 4-bit */
    __delay_ms(5);
    LCD_NIBBLE(0x30);
    __delay_ms(1);
    LCD_NIBBLE(0x30);
    __delay_ms(1);
    LCD_NIBBLE(0x20);
    __delay_ms(1);
    lcd_cmd(0x28);                  /* 4-bit, 2 lines, 5x8 dots */
    lcd_cmd(0x08);                  /* display off */
    lcd_cmd(0x01);                  /* clear */
    __delay_ms(2);                  /* clear takes up to 1.6 ms: extra wait */
    lcd_cmd(0x06);                  /* move right after each character */
    lcd_cmd(0x0C);                  /* display on, no cursor */
}

/* Write a whole line (1 or 2), padded with spaces to 16 characters */
static void lcd_line(uint8_t line, const char *s)
{
    uint8_t n = 16;

    lcd_cmd(line == 1 ? 0x80 : 0xC0);
    while (*s && n) {
        lcd_data(*s++);
        n--;
    }
    while (n--)
        lcd_data(' ');
}

static void lcd_show(const char *line1, const char *line2)
{
    lcd_line(1, line1);
    lcd_line(2, line2);
}

/* LCD addresses: line 1 starts at 0x80, line 2 at 0xC0 */
#define L1(col)  ((uint8_t)(0x80 + (col)))
#define L2(col)  ((uint8_t)(0xC0 + (col)))

/* Write 0-99 as two digits at an LCD address */
static void lcd_num(uint8_t addr, uint8_t v)
{
    lcd_cmd(addr);
    lcd_data((char)('0' + v / 10));
    lcd_data((char)('0' + v % 10));
}

/* Write "hh:mm" (or "mm:ss") at an LCD address */
static void lcd_time(uint8_t addr, uint8_t h, uint8_t m)
{
    lcd_num(addr, h);
    lcd_data(':');
    lcd_num((uint8_t)(addr + 3), m);
}

/* ============================================ RFID reader (MFRC522)
   SPI done by hand ("bit-banged"): the PIC's own SPI clock pin is a
   stepper pin. Mode 0, most significant bit first. */
#if !SIM_CARDS
static uint8_t spi_xfer(uint8_t out)
{
    uint8_t in = 0;

    for (uint8_t bit = 0; bit < 8; bit++) {
        RC_MOSI = (out & 0x80) ? 1 : 0;
        RC_SCK = 1;
        in = (uint8_t)(in << 1);
        if (RC_MISO)
            in |= 1;
        out = (uint8_t)(out << 1);
        RC_SCK = 0;
    }
    return in;
}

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

static void rfid_init(void)
{
    rc_write(0x01, 0x0F);           /* soft reset */
    __delay_ms(50);
    rc_write(0x2A, 0x80);           /* timer: 5 ms answer timeout */
    rc_write(0x2B, 0xA9);
    rc_write(0x2C, 0x00);
    rc_write(0x2D, 0xC8);
    rc_write(0x15, 0x40);           /* 100 % ASK modulation */
    rc_write(0x11, 0x3D);           /* CRC preset 6363h */
    rc_write(0x14, rc_read(0x14) | 0x03);   /* antenna on */
    tx_text("RFID,");               /* 91 or 92 = the reader answers */
    uint8_t v = rc_read(0x37);
    tx("0123456789ABCDEF"[v >> 4]);
    tx("0123456789ABCDEF"[v & 0x0F]);
    tx_end();
}

/* Send what is in the FIFO and wait for the card: true if it answered */
static bool rc_transceive(void)
{
    rc_write(0x01, 0x0C);                       /* Transceive */
    rc_write(0x0D, rc_read(0x0D) | 0x80);       /* StartSend */
    for (uint8_t wait = 40; wait; wait--) {
        uint8_t irq = rc_read(0x04);
        if (irq & 0x30)                         /* answer received */
            return (rc_read(0x06) & 0x13) == 0; /* and no error */
        if (irq & 0x01)                         /* timeout: no card */
            return false;
    }
    return false;
}

/* Is a card on the reader? If so, its ID goes into uid[] */
static bool card_read(void)
{
    rc_write(0x01, 0x00);           /* REQA: any card there? */
    rc_write(0x04, 0x7F);
    rc_write(0x0A, 0x80);
    rc_write(0x09, 0x26);
    rc_write(0x0D, 0x07);
    if (!rc_transceive())
        return false;
    rc_write(0x01, 0x00);           /* anticollision: send your ID */
    rc_write(0x04, 0x7F);
    rc_write(0x0A, 0x80);
    rc_write(0x09, 0x93);
    rc_write(0x09, 0x20);
    rc_write(0x0D, 0x00);
    if (!rc_transceive() || rc_read(0x0A) != 5)
        return false;
    for (uint8_t i = 0; i < 5; i++)
        uid[i] = rc_read(0x09);
    /* 4 ID bytes and a check byte: their XOR must match */
    return (uint8_t)(uid[0] ^ uid[1] ^ uid[2] ^ uid[3]) == uid[4];
}
#else
/* Simulation: a short press of the big button is a card tap, counted
   when the button is let go (a press held for HELP is not a tap) */
static bool btn_was_down;

static bool card_read(void)
{
    uid[0] = 0xDE;
    uid[1] = 0xAD;
    uid[2] = 0xBE;
    uid[3] = 0x01;
    bool down = BUTTON == 0;
    if (down && !btn_was_down)
        help_press = false;         /* a new press */
    bool tap = btn_was_down && !down && !help_press;
    btn_was_down = down;
    return tap;
}
#endif

/* =================================================== registered cards
   Data EEPROM: reading is instant; writing a byte takes about 5 ms and
   needs the 0x55, 0xAA unlock sequence with interrupts off. */
static uint8_t ee_read(uint8_t addr)
{
    EEADR = addr;
    EECON1bits.EEPGD = 0;           /* data memory, not program memory */
    EECON1bits.RD = 1;
    return EEDATA;
}

static void ee_write(uint8_t addr, uint8_t value)
{
    EEADR = addr;
    EEDATA = value;
    EECON1bits.EEPGD = 0;
    EECON1bits.WREN = 1;
    di();                           /* nothing may come between 55 and AA */
    EECON2 = 0x55;
    EECON2 = 0xAA;
    EECON1bits.WR = 1;
    ei();
    while (EECON1bits.WR)           /* about 5 ms */
        continue;
    EECON1bits.WREN = 0;
}

/* Which entry (0-3) holds the card in uid[]? 0xFF = not registered */
static uint8_t card_find(void)
{
    for (uint8_t e = 0; e < MAX_CARDS; e++) {
        uint8_t a = (uint8_t)(E_CARDS + e * 5);
        if (ee_read(a) != 1)        /* empty entry (a new PIC reads 0xFF) */
            continue;
        uint8_t i;
        for (i = 0; i < 4; i++)
            if (ee_read((uint8_t)(a + 1 + i)) != uid[i])
                break;
        if (i == 4)                 /* all 4 ID bytes match */
            return e;
    }
    return 0xFF;
}

/* ================================================================ keypad
   4x4 keypad: rows RD0-RD3, columns RB1-RB4 (pulled up). One row at a
   time is made an output driving 0; a pressed key on that row pulls its
   column low. The other rows stay inputs. */
static const char KEYMAP[] = "123A456B789C*0#D";
static uint8_t kp_prev = 0xFF;      /* last scan */
static bool kp_done;                /* this press already reported */

/* row x 4 + column of a pressed key, or 0xFF for none */
static uint8_t keypad_scan(void)
{
    uint8_t mask = 0b00001110;      /* row 0 output, rows 1-3 inputs */

    for (uint8_t row = 0; row < 4; row++) {
        TRISD = mask;               /* RD4-RD7 stay outputs (the LCD) */
        NOP(); NOP(); NOP(); NOP(); /* let the row settle */
        uint8_t cols = (uint8_t)(~PORTB & 0b00011110);   /* pressed = 1 */
        if (cols) {
            TRISD = 0b00001111;     /* all rows idle again */
            uint8_t col = 3;
            if (cols & 0b00000010) col = 0;
            else if (cols & 0b00000100) col = 1;
            else if (cols & 0b00001000) col = 2;
            return (uint8_t)((row << 2) + col);
        }
        mask = (uint8_t)(((mask << 1) | 1) & 0x0F);  /* 1110 1101 1011 0111 */
    }
    TRISD = 0b00001111;
    return 0xFF;
}

/* Call every 20 ms or so. Returns a key once per press (after two equal
   scans, to skip contact bounce), otherwise 0. */
static char key_get(void)
{
    uint8_t idx = keypad_scan();
    if (idx != kp_prev) {
        kp_prev = idx;
        kp_done = false;
        return 0;
    }
    if (kp_done || idx == 0xFF)
        return 0;
    kp_done = true;
    return KEYMAP[idx];
}

/* Wait up to ms milliseconds for a key: the key, or 0 if none came */
static char wait_key(uint16_t ms)
{
    for (; ms >= 20; ms -= 20) {
        char k = key_get();
        if (k)
            return k;
        __delay_ms(20);
    }
    return 0;
}

/* ======================================================== lid servo */
/* The servo shares the PIC's 5 V rail, so it must never pull a big
   current at once. Instead of jumping to the new position, the pulse
   changes by SRV_STEP us per 20 ms frame (1000 us takes about 1 s), so
   the arm moves slowly and the current stays low. Then 10 more frames to
   settle, and the pulses stop: the gears hold the arm.
   Timer1 (1 us per count) times each pulse exactly; interrupts are off
   during the pulse so the 10 ms tick can't stretch it (the tick runs
   right after, nothing is lost). */
#define SRV_STEP    20
static uint16_t srv_now = SRV_LOCK; /* the last pulse sent */

static void servo_pulse(uint16_t us)
{
    T1CON = 0;                      /* Timer1 off, 1:1, internal clock */
    TMR1 = (uint16_t)(65536u - us);
    PIR1bits.TMR1IF = 0;
    di();
    SERVO = 1;
    T1CONbits.TMR1ON = 1;
    while (!PIR1bits.TMR1IF)
        ;
    SERVO = 0;
    ei();
    T1CON = 0;
    __delay_ms(18);
}

static void servo_pulses(bool lock)
{
    uint16_t target = lock ? SRV_LOCK : SRV_UNLOCK;
    while (srv_now != target) {     /* slow move */
        if (srv_now < target)
            srv_now = (target - srv_now > SRV_STEP) ? srv_now + SRV_STEP : target;
        else
            srv_now = (srv_now - target > SRV_STEP) ? srv_now - SRV_STEP : target;
        servo_pulse(srv_now);
    }
    for (uint8_t i = 0; i < 10; i++)    /* settle */
        servo_pulse(srv_now);
}

static void lid_lock(void)
{
    servo_pulses(true);
    tx_text("LID,LOCKED");
    tx_end();
}

static void lid_unlock(void)
{
    servo_pulses(false);
    tx_text("LID,UNLOCKED");
    tx_end();
}

/* ============================================= stepper and pill sensor */
static const uint8_t HALF_STEP[8] = { 0x01, 0x03, 0x02, 0x06, 0x04, 0x0C, 0x08, 0x09 };
static uint8_t phase;               /* 0-7: where the motor is in the pattern */
static bool seen;                   /* the IR sensor saw something fall */

/* One half-step forward (the caller waits 2 ms before the next) */
static void step(void)
{
#if CCW
    phase = (phase + 7) & 0x07;     /* backwards through the pattern */
#else
    phase = (phase + 1) & 0x07;
#endif
    PORTC = (uint8_t)((PORTC & 0xF0) | HALF_STEP[phase]);
}

/* Turn one compartment on, always the same way. 4096 half-steps don't
   divide by 6, so each move goes to where the next compartment starts:
   682 or 683 steps, and 6 moves make exactly one turn. The new position
   is saved first, so a power cut during the move can never give the same
   compartment twice. Calls ir_sample() every 2 ms if "watch" is set. */
static void ir_sample(void);
static void move_one(bool watch)
{
    uint8_t at = pos;
    pos = (uint8_t)((pos + 1) % COMPARTMENTS);
    ee_write(E_POS, pos);
    uint16_t n = (uint16_t)(TURN_STEPS * (at + 1u) / COMPARTMENTS) -
                 (uint16_t)(TURN_STEPS * at / COMPARTMENTS);
    for (uint16_t i = 0; i < n; i++) {              /* about 1.2 s */
        step();
        __delay_ms(2);
        if (watch)
            ir_sample();
    }
    PORTC &= 0xF0;                  /* coils off: the motor rests */
}

/* Called every 2 ms: any blocked sample means the pills fell.
   No counting: one pill or five, the answer is the same. */
static void ir_sample(void)
{
    if (IR_IN == 0)                 /* beam blocked: something fell */
        seen = true;
}

/* Turn one compartment, then wait for the pills to land.
   Returns false if the carousel was empty (nothing turned). */
static bool dispense(void)
{
    if (doses_left == 0) {
        tx_text("EMPTY");
        tx_end();
        lcd_show("REFILL NEEDED", "ASK YOUR CARER");
        __delay_ms(2000);
        return false;
    }
    tx_text("CARD");
    tx_end();
    LED_G = 0;
    lcd_show("DISPENSING...", "PLEASE WAIT");
    seen = false;

    move_one(true);                 /* saves the new position first */
    doses_left--;
    ee_write(E_DOSES, doses_left);
    for (uint16_t i = 0; i < WATCH_MS / 2 && !seen; i++) {  /* still falling */
        __delay_ms(2);
        ir_sample();
    }

    if (seen) {
        tx_text("DISP,OK");
        tx_end();
        lcd_show("TAKE YOUR PILLS", "PILLS DISPENSED");
    } else {                        /* nothing fell: empty or stuck */
        tx_text("DISP,NONE");
        tx_end();
        alert = true;
        lcd_show("NO PILLS SEEN", "CARER INFORMED");
    }
    __delay_ms(3000);
    return true;
}

/* The screen between taps */
static void show_ready(void)
{
    LED_R = alert || doses_left == 0;
#if !SIM_CARDS
    if (heat || cold)               /* stays on until the temperature is right */
        LED_R = 1;
#endif
    if (win_left && doses_left) {   /* a dose is due: that comes first */
        lcd_show("TAP YOUR CARD", "FOR YOUR PILLS");
    } else if (help) {
        lcd_show("HELP CALLED", "CARER COMING");
    } else if (doses_left == 0) {   /* empty, or not refilled since power-on */
        lcd_show("REFILL NEEDED", "CARER: PIN, 3");
    } else {
        lcd_show("NEXT DOSE IN", "      --C LEFT");  /* "01:45 25C LEFT 5" */
        lcd_time(L2(0), (uint8_t)(to_next / 60), (uint8_t)(to_next % 60));
        if (temp_ok)
            lcd_num(L2(6), temp_c);
        lcd_cmd(L2(15));
        lcd_data((char)('0' + doses_left));
    }
}

/* A message for 2 s */
static void message(const char *line1, const char *line2)
{
    lcd_show(line1, line2);
    __delay_ms(2000);
}

/* ========================================================= temperature
   DHT11 on RA0: one wire, pulled up to +5 V (the 3-pin DHT11 board has
   the pull-up on it). Every TEMP_SECS seconds the PIC pulls the line low
   for 20 ms (the DHT11 needs 18), then lets go. The DHT11 answers 80 us
   low, 80 us high, then sends 40 bits: each is 50 us low followed by
   26-28 us high for a 0 or 70 us high for a 1. The bytes are humidity,
   humidity tenths, temperature, temperature tenths and a check byte (the
   sum of the four). Timer0 counts 1 us steps and times each high pulse.
   The bits are only microseconds apart, so interrupts are off for the
   5 ms of a reading. The simulation has no DHT11: there it shows --C. */

/* What the last reading found (menu 5 shows it) */
enum { DHT_OK, DHT_NO_REPLY, DHT_LINE_LOW, DHT_BAD_BITS, DHT_BAD_SUM };

#if !SIM_CARDS
static uint8_t dht_fails;           /* bad readings in a row */
static uint8_t dht_data[5];
static uint8_t temp_secs = TEMP_SECS - 2;   /* first reading 2 s after start */

/* Receive the answer to the start signal; interrupts must be off */
static uint8_t dht_answer(void)
{
    DHT_TRIS = 1;                   /* let go: the pull-up takes it high */
    __delay_us(10);                 /* let the line rise (the DHT11 waits 20-40 us) */
    TMR0 = 0;
    while (DHT_PIN)                 /* the DHT11 pulls low to answer */
        if (TMR0 > 100) return DHT_NO_REPLY;
    TMR0 = 0;
    while (!DHT_PIN)                /* 80 us low */
        if (TMR0 > 150) return DHT_LINE_LOW;
    TMR0 = 0;
    while (DHT_PIN)                 /* 80 us high */
        if (TMR0 > 150) return DHT_BAD_BITS;
    /* The work between two bits must fit in the 50 us low gap, so it is
       kept short: two plain loops, and no shifts by a variable amount. */
    for (uint8_t n = 0; n < 5; n++) {
        uint8_t b = 0;
        for (uint8_t bit = 8; bit; bit--) {
            TMR0 = 0;
            while (!DHT_PIN)        /* 50 us low before each bit */
                if (TMR0 > 150) return DHT_BAD_BITS;
            TMR0 = 0;
            while (DHT_PIN)         /* the high pulse: its length is the bit */
                if (TMR0 > 150) return DHT_BAD_BITS;
            uint8_t us = TMR0;
            b = (uint8_t)(b << 1);
            if (us > 48)            /* 0 = 26-28 us, 1 = 70 us */
                b |= 1;
        }
        dht_data[n] = b;
    }
    if ((uint8_t)(dht_data[0] + dht_data[1] + dht_data[2] + dht_data[3]) != dht_data[4])
        return DHT_BAD_SUM;
    return DHT_OK;
}

/* One whole reading (about 25 ms). On DHT_OK, temp_c holds the result. */
static uint8_t dht_measure(void)
{
    if (!DHT_PIN)                   /* idle, the line must be high (pull-up) */
        return DHT_LINE_LOW;
    DHT_PIN = 0;                    /* start signal: latch 0, then drive the pin */
    DHT_TRIS = 0;
    __delay_ms(20);
    di();
    uint8_t r = dht_answer();
    DHT_TRIS = 1;
    ei();
    if (r == DHT_OK)
        temp_c = dht_data[2];       /* whole degrees */
    return r;
}
#endif

/* Main loop; new_second: at least one second has passed.
   Returns true if it showed a message (the screen needs redrawing). */
static bool temp_update(bool new_second)
{
#if SIM_CARDS
    (void)new_second;
    return false;
#else
    if (!new_second || ++temp_secs < TEMP_SECS)
        return false;
    temp_secs = 0;
    if (dht_measure() != DHT_OK) {
        if (dht_fails < 3 && ++dht_fails == 3) {    /* 3 bad readings in a row */
            temp_ok = false;
            tx_text("TEMP,ERR");
            tx_end();
            message("TEMP SENSOR", "NOT ANSWERING");
            return true;
        }
        return false;
    }
    temp_ok = true;
    dht_fails = 0;

    /* 1 C of hysteresis, so an alert doesn't flicker at the limit */
    if (heat && temp_c < HEAT_C - 1)
        heat = false;
    if (cold && temp_c > COLD_C + 1)
        cold = false;
    if (!heat && temp_c >= HEAT_C) {
        heat = true;
        alert = true;
        tx_text("HEAT,");
        tx_num(temp_c);
        tx_end();
        message("MEDS TOO HOT", "KEEP BELOW 30 C");
        return true;
    }
    if (!cold && temp_c <= COLD_C) {
        cold = true;
        alert = true;
        tx_text("COLD,");
        tx_num(temp_c);
        tx_end();
        message("MEDS TOO COLD", "KEEP ABOVE 15 C");
        return true;
    }
    return false;
#endif
}

/* ============================================================ caretaker */
/* Menu 1: register the next card tapped */
static void add_card(void)
{
    bool got = false;

    lcd_show("TAP THE NEW CARD", "*=CANCEL");
    for (uint16_t t = 0; t < 400 && !got; t++) {   /* about 10 s */
        if (key_get() == '*')
            return;
        got = card_read();
        __delay_ms(20);
    }
    if (!got)
        return;
    if (card_find() != 0xFF) {
        message("CARD ALREADY", "REGISTERED");
        return;
    }
    uint8_t e;
    for (e = 0; e < MAX_CARDS; e++)             /* first empty entry */
        if (ee_read((uint8_t)(E_CARDS + e * 5)) != 1)
            break;
    if (e == MAX_CARDS) {
        message("CARD LIST FULL", "CLEAR WITH 2");
        return;
    }
    uint8_t a = (uint8_t)(E_CARDS + e * 5);
    for (uint8_t i = 0; i < 4; i++)             /* the ID first, */
        ee_write((uint8_t)(a + 1 + i), uid[i]);
    ee_write(a, 1);                             /* then mark it in use */
    tx_text("CARD,SAVED");
    tx_end();
    message("CARD REGISTERED", "");
}

/* Menu 2: remove every card */
static void clear_cards(void)
{
    lcd_show("CLEAR ALL CARDS?", "#=YES  *=NO");
    if (wait_key(10000) != '#')
        return;
    for (uint8_t e = 0; e < MAX_CARDS; e++)
        ee_write((uint8_t)(E_CARDS + e * 5), 0);
    tx_text("CARDS,CLEARED");
    tx_end();
    message("ALL CARDS", "REMOVED");
}

/* Menu 3: turn on to the blank, then the caretaker loads compartments 1-5 */
static void refill(void)
{
    doses_left = 0;
    ee_write(E_DOSES, 0);
    if (pos != 0) {                 /* same direction as always, never back */
        lcd_show("TURNING TO", "THE START...");
        while (pos != 0)
            move_one(false);
    }
    lcd_show("LOAD SLOTS 1-5", "THEN PRESS #");
    if (wait_key(60000) != '#')
        return;
    doses_left = DOSES;
    ee_write(E_DOSES, DOSES);
    tx_text("REFILL,OK");
    tx_end();
    lcd_show("REFILL DONE", "  DOSES READY");
    lcd_cmd(L2(0));
    lcd_data((char)('0' + DOSES));
    __delay_ms(2000);
}


/* Menu 4: type 1 or 2 digits (minutes), then #. * cancels.
   Returns 1-99, or 0 if cancelled. */
static uint8_t enter_minutes(void)
{
    uint8_t v = 0, n = 0;

    lcd_show("FIRST DOSE IN", "__ MIN    #=OK");
    for (;;) {
        char k = wait_key(15000);
        if (k == 0 || k == '*')     /* nothing typed for 15 s, or cancel */
            return 0;
        if (k == '#' && v != 0)
            return v;
        if (k >= '0' && k <= '9' && n < 2) {
            v = (uint8_t)(v * 10 + (k - '0'));
            lcd_cmd(L2(n));
            lcd_data(k);
            n++;
        }
    }
}

/* A key was pressed while idle: check the PIN, then run the menu.
   (PIN entry and the menu are in one function to keep the PIC's
   8-level call stack shallow.) */
static char carer_pin[4] = { '1', '2', '3', '4' };  /* the first PIN; menu 6 changes it */

/* Type a PIN: digits show as stars, * clears, # ends. key: a key already
   pressed, or 0. Returns how many digits came before # (4 = a whole PIN),
   or 0xFF if nothing was typed for 15 s. */
static uint8_t read_pin(const char *title, char key, char *pin)
{
    uint8_t n = 0;

    lcd_show(title, "");
    for (;;) {
        if (key == '*') {
            n = 0;
            lcd_line(2, "");
        } else if (key == '#') {
            return n;
        } else if (key >= '0' && key <= '9' && n < 4) {
            pin[n] = key;
            lcd_cmd(L2(6 + n));
            lcd_data('*');          /* a star, never the digit */
            n++;
        }
        key = wait_key(15000);
        if (key == 0)
            return 0xFF;
    }
}

static bool same_pin(const char *a, const char *b)
{
    return a[0] == b[0] && a[1] == b[1] && a[2] == b[2] && a[3] == b[3];
}

static void carer_session(char key)
{
    char pin[4], again[4];

    uint8_t n = read_pin("ENTER PIN  #=OK", key, pin);  /* the first key is in "key" */
    if (n == 0xFF)                  /* nothing typed for 15 s: give up */
        return;
    if (n != 4 || !same_pin(pin, carer_pin)) {
        tx_text("PIN,WRONG");
        tx_end();
        message("WRONG PIN", "");
        return;
    }

    tx_text("CARER,IN");
    tx_end();
    alert = false;                  /* the caretaker has seen the alerts */
    help = false;                   /* and answered the HELP call */
    LED_R = 0;
    lcd_show("LID UNLOCKED", "D = LOCK + EXIT");
    lid_unlock();                   /* takes 1 s: the message stays meanwhile */
    __delay_ms(1000);
    for (;;) {
        lcd_show("1ADD 2CLR 3FILL", "4TIM 5TST 6PIN D");
        key = wait_key(30000);      /* 30 s without a key ends the session */
        if (key == '1') {
            add_card();
        } else if (key == '2') {
            clear_cards();
        } else if (key == '3') {
            refill();
        } else if (key == '4') {    /* first dose in n minutes */
            uint8_t m = enter_minutes();
            if (m) {
                count_seconds();    /* count what has passed, then start again */
                missed = 0;
                to_next = m * 60u;
                win_left = 0;
                taken = false;
                tx_text("FIRST,");
                tx_num(m);
                tx_end();
                lcd_show("FIRST DOSE IN", "   MIN");    /* "05 MIN" */
                lcd_num(L2(0), m);
                __delay_ms(2000);
            }
        } else if (key == '5') {    /* sensor test: until a key, at most 60 s */
            const char *dht = "DHT11: ...";
            for (uint16_t t = 0; t < 600; t++) {
#if !SIM_CARDS
                if (t % 20 == 0) {  /* a DHT11 reading every 2 s */
                    uint8_t r = dht_measure();
                    dht = r == DHT_OK       ? "DHT11:   C OK"  :
                          r == DHT_NO_REPLY ? "DHT11: NO REPLY" :
                          r == DHT_LINE_LOW ? "DHT11: LINE LOW" :
                          r == DHT_BAD_BITS ? "DHT11: BAD BITS" :
                                              "DHT11: BAD SUM";
                    if (r == DHT_OK) {
                        temp_ok = true;
                        dht_fails = 0;
                    }
                }
#endif
                /* "IR CLEAR SLOT 3" / "DHT11: 25C OK" */
                lcd_show(IR_IN ? "IR CLEAR SLOT" : "IR BLOCK SLOT", dht);
                lcd_cmd(L1(14));
                lcd_data((char)('0' + pos));
                if (temp_ok && dht[7] == ' ')
                    lcd_num(L2(7), temp_c);
                if (wait_key(100))
                    break;
            }
        } else if (key == '6') {    /* change the PIN: type it twice */
            n = read_pin("NEW PIN    #=OK", 0, pin);
            if (n == 0xFF)
                continue;
            if (n != 4) {
                message("PIN NEEDS", "4 DIGITS");
                continue;
            }
            n = read_pin("AGAIN      #=OK", 0, again);
            if (n != 4 || !same_pin(pin, again)) {
                message("NOT THE SAME", "PIN NOT CHANGED");
                continue;
            }
            ee_write(E_PIN_OK, 0);  /* not valid while half written */
            for (uint8_t i = 0; i < 4; i++) {
                carer_pin[i] = pin[i];
                ee_write((uint8_t)(E_PIN + i), (uint8_t)pin[i]);
            }
            ee_write(E_PIN_OK, 0xA5);
            tx_text("PIN,CHANGED");
            tx_end();
            message("PIN CHANGED", "");
        } else if (key == 'D' || key == 0) {
            break;
        }
    }
    lcd_show("LOCKING THE LID", "PLEASE WAIT");
    lid_lock();
    tx_text("CARER,OUT");
    tx_end();
}

/* ================================================================ main */
void main(void)
{
    OSCCON = 0b01100000;            /* 4 MHz internal oscillator */
    ANSEL = 0;                      /* every pin digital */
    ANSELH = 0;
    PORTA = 0;
    PORTB = 0;
    PORTC = 0;
    PORTD = 0;
    PORTE = 0;
    RC_NSS = 1;                     /* RFID not selected */
    TRISA = 0b00111001;             /* RA3 RA4 in; RA1 RA2 RA6 RA7 out */
    TRISB = 0b11111111;
    TRISC = 0b10000000;             /* RC0-RC3 motor, RC4 servo, RC6 TX out */
    TRISD = 0b00001111;             /* RD4-RD7 LCD out */
    TRISE = 0b00000000;
    WPUB = 0b11111111;              /* pull-ups on PORTB (button, switch, keypad) */
    OPTION_REG = 0b00001000;        /* PORTB pull-ups on; Timer0 counts 1 us
                                       steps (prescaler to the watchdog) */
    SPBRG = 25;                     /* 9600 baud at 4 MHz */
    TXSTA = 0b00100100;             /* transmitter on, high speed */
    RCSTA = 0b10010000;             /* serial port on */
    PR2 = 124;                      /* Timer2: 125 x 16 us = 2 ms ... */
    T2CON = 0b00100110;             /* ... x 5 (postscaler) = 10 ms; on, 1:16 */
    PIE1bits.TMR2IE = 1;
    INTCONbits.PEIE = 1;
    ei();                           /* interrupts on: the clock runs */

    tx_text("READY");
    tx_end();
    lcd_begin();
    lid_lock();                     /* the lid starts locked */
#if !SIM_CARDS
    rfid_init();
#endif
    if (ee_read(E_PIN_OK) == 0xA5)  /* a PIN set with menu 6 */
        for (uint8_t i = 0; i < 4; i++) {
            uint8_t p = ee_read((uint8_t)(E_PIN + i));
            if (p >= '0' && p <= '9')
                carer_pin[i] = (char)p;
        }
    pos = ee_read(E_POS);           /* where the carousel was left */
    doses_left = ee_read(E_DOSES);
    if (pos >= COMPARTMENTS || doses_left > DOSES) {    /* new PIC: 0xFF */
        pos = 0;                    /* blank over the hole (turn it there) */
        doses_left = 0;
    } else if (doses_left) {        /* the position decides: a power cut */
        doses_left = (uint8_t)(DOSES - pos);    /* mid-dose can't repeat it */
        if (pos == 0)
            doses_left = DOSES;
    }
    show_ready();                   /* REFILL NEEDED until the caretaker refills */

    bool armed = true;              /* false until the last card is taken away */
    uint8_t gone = 0;               /* card checks in a row without a card */
    uint8_t tick = 0;
    for (;;) {                      /* every 20 ms: */
        bool redraw = count_seconds();  /* a second passed: new countdown */
        if (temp_update(redraw))    /* the DHT11, every 5 s */
            redraw = true;

        while (missed) {            /* a window ended and nobody tapped */
            missed--;
            alert = true;
            tx_text("MISSED");
            tx_end();
            message("DOSE MISSED", "CARER INFORMED");
            redraw = true;
        }

        char key = key_get();       /* a key: the caretaker */
        if (key) {
            carer_session(key);
            armed = false;          /* a card just registered must be lifted first */
            gone = 0;
            redraw = true;
        }

        if (++tick >= 5) {          /* every 100 ms: the big button, a card */
            tick = 0;
            static uint8_t held;    /* 100 ms steps the big button is down */
            if (BUTTON == 0) {
                if (held < 255)
                    held++;
                if (held == HELP_HOLD) {    /* held 2 s: HELP */
                    help = true;
                    help_press = true;
                    alert = true;
                    tx_text("HELP");
                    tx_end();
                    message("HELP CALLED", "CARER COMING");
                    redraw = true;
                }
            } else {
#if !SIM_CARDS
                if (held != 0 && held < HELP_HOLD) {    /* a short press */
                    message("FOR HELP, HOLD", "THE BUTTON 2 S");
                    redraw = true;
                }
#endif
                held = 0;
            }

            bool card = card_read();
            if (card && armed) {
                armed = false;      /* one dose per tap */
                if (card_find() == 0xFF) {
                    tx_text("CARD,UNKNOWN");
                    tx_end();
                    message("UNKNOWN CARD", "ASK YOUR CARER");
                } else if (win_left) {
                    if (dispense()) {   /* this dose is given */
                        win_left = 0;
                        taken = true;
                    }
                } else if (doses_left == 0) {
                    message("REFILL NEEDED", "ASK YOUR CARER");
                } else if (taken) {
                    message("DOSE ALREADY", "TAKEN");
                } else {            /* between doses: how long to wait? */
                    count_seconds();
                    lcd_show("NOT YET", "NEXT IN");
                    lcd_time(L2(8), (uint8_t)(to_next / 60), (uint8_t)(to_next % 60));
                    __delay_ms(2000);
                }
                redraw = true;
            }
            if (card)
                gone = 0;
            else if (!armed && ++gone >= 10)
                armed = true;       /* no card for 1 s: ready for the next */
        }

        if (redraw)
            show_ready();
        /* green LED: blinks once a second while a dose is due */
        LED_G = win_left != 0 && doses_left != 0 && ticks < 50;
        if (help)                   /* red LED: fast blink while HELP is called */
            LED_R = (ticks / 12) & 1;
        __delay_ms(20);
    }
}
