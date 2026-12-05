/*
 * carecarousel.h - what every CareCarousel C file shares
 *
 * CareCarousel: a once-a-day pill dispenser for older adults.
 * ELE3614 Microcontroller Systems portfolio (HCT).
 * PIC16F887 on its 4 MHz internal oscillator, MPLAB XC8 C compiler.
 *
 * This C version behaves exactly like src/carecarousel.asm: same pins,
 * same register settings, same LCD text and the same serial log.
 *
 * Files (each one is one part of the system):
 *   main.c        configuration bits, start-up, register set-up, main loop
 *   isr.c         the interrupt routine: Timer2 tick, stepper, servo pulse,
 *                 IR pill counting, button timing, serial receive
 *   timebase.c    10 ms jobs, the clock, the LEDs, once-a-second jobs
 *   dispenser.c   the dose state machine (due, dispense, check, missed)
 *   carer.c       carer PIN, lockout, menu, homing (refill)
 *   inputs.c      keypad, big button, lid switch, temperature (DHT11 or LM35)
 *   actuators.c   motor moves, servo latch, alarm hum
 *   cards.c       card taps and the card table in EEPROM
 *   rfid.c        MFRC522 reader over bit-banged SPI (hardware build)
 *   serial.c      receiving lines and sending the checksummed log
 *   commands.c    the PC commands (T, S, F, D, N, P, LU, LC, X, ...)
 *   storage.c     data EEPROM: read, write, checksum, settings
 *   lcd.c         the 16x2 HD44780 display in 4-bit mode
 *
 * Build: see README.md ("C version").
 */
#ifndef CARECAROUSEL_H
#define CARECAROUSEL_H

#include <xc.h>
#include <stdint.h>
#include <stdbool.h>

#define _XTAL_FREQ 4000000UL        /* 4 MHz: used by __delay_ms/us() */

#ifndef SIM_CARDS
#define SIM_CARDS 0     /* 1 = simulation build: the PC stands in for cards */
#endif

/* Temperature sensor. The board uses a DHT11 on RA0. The simulation build
   uses an LM35 on AN0 (SimulIDE's circuit has a dial voltage for it);
   build with -DTEMP_LM35=1 to use an LM35 on the board as well. */
#ifndef TEMP_LM35
#define TEMP_LM35 SIM_CARDS /* 1 = LM35 on AN0, 0 = DHT11 on RA0 */
#endif

/* ------------------------------------------------------------- pins */
#define LED_G       PORTAbits.RA1   /* green LED: DOSE READY */
#define LED_R       PORTAbits.RA2   /* red LED: ALERT */
#define RC_MISO     PORTAbits.RA3   /* RFID data in (3.3 V, TTL input) */
#define IR_IN       PORTAbits.RA4   /* IR sensor: 0 = a pill is passing */
#define LID_SW      PORTAbits.RA5   /* lid switch: 1 = open */
#define RC_SCK      PORTAbits.RA6   /* RFID clock (through a divider) */
#define RC_MOSI     PORTAbits.RA7   /* RFID data out (through a divider) */
#define BUTTON      PORTBbits.RB0   /* big button: 0 = pressed */
#define HOME_SW     PORTBbits.RB5   /* home switch: 0 = at home */
#define SERVO       PORTCbits.RC4   /* servo signal (lid latch) */
#define TP1         PORTCbits.RC5   /* test point: high while the ISR runs */
#define DHT_PIN     PORTAbits.RA0   /* DHT11 data (10k pull-up to +5 V) */
#define DHT_TRIS    TRISAbits.TRISA0
#define LCD_RS      PORTEbits.RE0
#define LCD_E       PORTEbits.RE1
#define RC_NSS      PORTEbits.RE2   /* RFID chip select (the board's SDA) */
/* Keypad: rows RD0-RD3, columns RB1-RB4. LCD data: RD4-RD7.
   Stepper (ULN2003 IN1-IN4): RC0-RC3; RC2 also carries the PWM hum. */

/* -------------------------------------------------------- constants */
#define SLOT_STEPS  512u    /* half-steps per compartment (4096 per turn / 8) */
#define HOME_STEPS  4096u   /* homing gives up after one full turn */
#define WINDOW_MIN  30      /* dose window, minutes */
#define HELP_TICKS  250     /* button held 250 x 10 ms = 2.5 s -> HELP */
#define IR_ON_N     1       /* blocked 2 ms samples that start a pill */
#define IR_OFF_N    2       /* clear samples that end it */
#define SRV_LOCK    1000u   /* servo pulse in us (1 Timer1 count = 1 us); */
#define SRV_UNLOCK  2000u   /*   calibrate both on the real latch */
#define HEAT_C      30      /* HEAT alert at 30 C, clears below 29 C */
#define COLD_C      15      /* COLD alert at 15 C, clears above 16 C */
#define DHT_PERIOD  30      /* seconds between DHT11 readings */

/* States of the dose state machine (dispenser.c and carer.c) */
enum {
    S_IDLE,     /* between doses */
    S_DUE,      /* dose time: waiting for the user's card */
    S_MOVE,     /* the carousel is turning one slot */
    S_CHECK,    /* watching the IR beam 3 s more */
    S_FAULT,    /* locked until a carer logs in */
    S_PIN,      /* carer card seen: waiting for the PIN */
    S_MENU,     /* carer session */
    S_HOME,     /* homing (refill) */
    S_MSG,      /* holding a message for 2.5 s */
    S_SETUP     /* no carer card yet: the first card becomes one */
};

/* Data EEPROM map */
#define EE_MAGIC    0xC7    /* "this EEPROM has been set up" */
#define E_MAGIC     0x00
#define E_PIN       0x01    /* 4 ASCII digits, 0x01-0x04 */
#define E_DOSEH     0x05
#define E_DOSEM     0x06
#define E_PILLS     0x07
#define E_SLOT      0x08    /* next compartment 1-7, 8 = empty, 0 = not homed */
#define E_BUSY      0x09    /* 1 = a dose was moving (write-ahead flag) */
#define E_LASTDAY   0x0A    /* weekday of the last dose, 0xFF = none */
#define E_LOCKLVL   0x0B    /* PIN lockout level 0-4 */
#define E_SUM       0x0F    /* checksum of 0x00-0x0E */
#define E_CARDS     0x10    /* 4 cards x (role, 4 UID bytes), 0x10-0x23 */

/* Card roles stored in the card table */
#define ROLE_NONE   0
#define ROLE_USER   1
#define ROLE_CARER  2

/* --------------------------------------- variables shared with the ISR
   "volatile" tells the compiler that the interrupt can change these at
   any moment, so it must read them from RAM every time. */
extern volatile uint8_t  rx_buf[16];    /* receive ring buffer */
extern volatile uint8_t  rx_head;       /* written by the ISR */
extern volatile uint8_t  rx_tail;       /* written by the main loop */
extern volatile uint16_t steps;         /* half-steps still to move */
extern volatile bool     homing;        /* stop at the home switch */
extern volatile bool     home_ok;       /* the home switch was found */
extern volatile bool     motor_done;    /* a move has ended */
extern volatile bool     ir_window;     /* count pills now */
extern volatile bool     ir_blocked;    /* a pill is in the beam */
extern volatile uint8_t  ir_run;        /* equal samples in a row */
extern volatile uint8_t  ir_count;      /* pills counted */
extern volatile uint8_t  ir_ticks;      /* time the beam was blocked */
extern volatile bool     tick_10ms;     /* set every 10 ms */
extern volatile bool     btn_short;     /* short press seen */
extern volatile bool     btn_help;      /* long press (HELP) seen */
extern volatile uint8_t  srv_frames;    /* servo pulses still to send */
extern volatile uint16_t srv_pulse;     /* servo pulse width, us */

/* ---------------------------------------------- other shared variables */
/* state machine */
extern uint8_t state, next_state;
extern bool redraw;                     /* the screen needs redrawing */
extern bool alert;                      /* red LED on until a carer logs in */
extern bool session;                    /* a carer is logged in */
extern bool locked;                     /* the servo latch is locked */
extern bool lid_open;                   /* debounced lid switch */
extern bool learn, learn_carer;         /* next card tapped is learnt */
/* clock (timebase.c) */
extern uint8_t sec, minute, hour, day;  /* day: 0 = Monday ... 6 = Sunday */
extern uint16_t minute_of_day;          /* 0-1439 */
extern bool clock_ok, fast_clock;
extern uint8_t done_day;                /* today's window already handled */
extern uint8_t temp_c;                  /* temperature, C */
#if !TEMP_LM35
extern bool temp_ok;                    /* temp_c holds a good DHT11 reading */
extern uint8_t t_dht;                   /* DHT11 start pulse, 10 ms steps */
#endif
/* countdowns: t_key, t_msg, t_card, t_hum tick every 10 ms;
   t_ir, t_same, t_liddb every 100 ms; t_sess and t_lock every second */
extern uint8_t t_key, t_msg, t_card, t_hum, t_ir, t_same, t_liddb, t_sess;
extern uint16_t t_lock;
/* settings (storage.c), copied from EEPROM */
extern uint8_t dose_h, dose_m, pills, slot, last_day, lock_level;
extern uint16_t dose_minute;            /* dose time as minute of the day */
/* cards (cards.c) */
extern uint8_t uid[5];                  /* last card read: 4 bytes + check */
#if SIM_CARDS
extern bool sim_card, sim_carer;        /* K,U / K,C typed on the PC */
extern uint8_t sim_key;                 /* Y,k typed on the PC */
#endif

/* ----------------------------------------------------------- functions */
/* timebase.c */
void timebase_10ms(void);
void second_jobs(void);
/* dispenser.c */
void state_run(void);
void show_msg(uint8_t then);
bool can_show(void);
void enter_fault(void);
void enter_setup(void);
void start_dispense(void);
/* carer.c */
void enter_pin(void);
void st_pin(void);
void pin_key(char key);
void st_menu(void);
void menu_key(char key);
void st_home(void);
/* inputs.c */
void key_poll(void);
void button_poll(void);
void lid_poll(void);
void read_temp(void);
#if !TEMP_LM35
void dht_poll(void);
#endif
/* actuators.c */
void set_steps(uint16_t n);
bool motor_busy(void);
void servo_lock(void);
void servo_unlock(void);
void chirp(void);
void alarm(void);
/* cards.c */
void card_poll(void);
bool has_carer(void);
void card_clear(void);
/* rfid.c */
void rfid_init(void);
bool rfid_read_uid(void);
/* serial.c */
void rx_poll(void);
void tx_ch(char c);
void tx_text(const char *s);
void tx_num(uint8_t v);
void tx_2dig(uint8_t v);
char hex_digit(uint8_t v);
void log_text(const char *s);
void log_dt(void);
void log_end(void);
void log_event(const char *s);
/* commands.c */
void do_command(uint8_t *line, uint8_t len);
/* storage.c */
uint8_t ee_read(uint8_t addr);
void ee_write(uint8_t addr, uint8_t value);
void ee_sum_save(void);
void settings_load(void);
void dose_to_minutes(void);
/* lcd.c */
void lcd_begin(void);
void lcd_cmd(uint8_t c);
void lcd_data(char c);
/* Move to line 1 or 2, column 0-15 (DDRAM address 0x00 or 0x40). A macro,
   not a function, to save a level of hardware stack. */
#define lcd_goto(line, col)  lcd_cmd((uint8_t)(0x80 | (((line) - 1) << 6) | (col)))
void lcd_text(const char *s);
void lcd_line(uint8_t line, const char *s);
void lcd_show(const char *line1, const char *line2);
void lcd_2dig(uint8_t v);
void lcd_dose_time(void);

#endif
