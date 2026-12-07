/*
 * main.c - configuration bits, start-up, register set-up and main loop
 *
 * The main loop never waits: each job checks whether it has something
 * to do, does a little, and returns. Anything that must happen on time
 * (motor steps, servo pulses, watching the IR sensor, timing the button,
 * receiving serial bytes) happens in the interrupt routine (isr.c).
 */
#include "carecarousel.h"

/* ------------------------------------------------- configuration bits */
#pragma config FOSC = INTRC_NOCLKOUT /* internal oscillator; RA6/RA7 are I/O */
#pragma config WDTE = ON        /* watchdog on (about 2.1 s, see WDTCON) */
#pragma config PWRTE = ON       /* power-up timer on */
#pragma config MCLRE = ON       /* MCLR pin is reset (R1 10k + button) */
#pragma config CP = OFF         /* turn CP and CPD on in the final build */
#pragma config CPD = OFF        /*   so the PIN can't be read out */
#pragma config BOREN = ON       /* brown-out reset on */
#pragma config IESO = OFF
#pragma config FCMEN = OFF
#pragma config LVP = OFF        /* RB3 is a keypad column */
#pragma config BOR4V = BOR40V   /* brown-out reset at 4.0 V */
#pragma config WRT = OFF

/* Why did the PIC reset? Read the flags before anything clears them.
   0 = MCLR button (or other), 1 = power-on, 2 = brown-out, 3 = watchdog.
   The start-up code that runs before main() would spoil the STATUS
   register's TO bit, so the compiler saves it in __timeout (build option
   -mresetbits). */
static uint8_t reset_cause(void)
{
    uint8_t cause = 0;

    if (!PCONbits.nBOR) cause = 2;
    if (!PCONbits.nPOR) cause = 1;
    PCONbits.nPOR = 1;              /* re-arm both flags for next time */
    PCONbits.nBOR = 1;
    if (!__timeout) cause = 3;
    return cause;
}

/* Log "RESET,<cause>" and "READY" */
static void log_reset(uint8_t cause)
{
    log_text("RESET,");
    if (cause == 1)      tx_text("POWER");
    else if (cause == 2) tx_text("BROWNOUT");
    else if (cause == 3) tx_text("WATCHDOG");
    else                 tx_text("MCLR");
    log_end();
    log_text("READY");
    log_end();
}

/* Register set-up, in the course's order and with its 4 MHz values */
static void setup(void)
{
    PORTA = 0;
    PORTB = 0;
    PORTC = 0;
    PORTD = 0;                      /* keypad row latches stay 0 */
    PORTE = 0;
    RC_NSS = 1;                     /* RFID not selected */

    OSCCON = 0b01100000;            /* 4 MHz internal oscillator */
    TRISA = 0b00111001;             /* RA0 RA3 RA4 RA5 in, RA1 RA2 RA6 RA7 out
                                       (RA0: LM35, or DHT11 data) */
    TRISB = 0b11111111;             /* PORTB all inputs */
    TRISC = 0b10000000;             /* RC7 = RX in, the rest out */
    TRISD = 0b00001111;             /* keypad rows idle as inputs, LCD out */
    TRISE = 0b00000000;             /* RE0-RE2 out */
    WPUB = 0b11111111;              /* weak pull-ups on PORTB */
    CLRWDT();                       /* before moving the prescaler */
    OPTION_REG = 0b00001000;        /* pull-ups on, INT on the falling edge,
                                       prescaler to the watchdog at 1:1
                                       (so Timer0 counts 1 us: DHT11) */
    PR2 = 124;                      /* Timer2: 125 x 16 us = 2 ms */
    SPBRG = 25;                     /* 9600 baud at 4 MHz with BRGH = 1 */
    SPBRGH = 0;
    TXSTA = 0b00100100;             /* TXEN, BRGH */
#if TEMP_LM35
    ADCON1 = 0b10000000;            /* ADC right-justified, VDD/VSS reference */
#endif
    PIE1bits.TMR2IE = 1;            /* interrupts: Timer2, receive, CCP2 */
    PIE1bits.RCIE = 1;
    PIE2bits.CCP2IE = 1;
#if TEMP_LM35
    ANSEL = 0b00000001;             /* only AN0 is analog (the LM35) */
#else
    ANSEL = 0;                      /* all digital: RA0 is the DHT11 data line */
#endif
    ANSELH = 0;
    WDTCON = 0b00010110;            /* watchdog 1:65536, about 2.1 s */
    RCSTA = 0b10010000;             /* SPEN, CREN */
#if TEMP_LM35
    ADCON0 = 0b01000001;            /* ADC Fosc/8 (TAD = 2 us), AN0, on */
#endif
    T2CON = 0b00000110;             /* Timer2 on, prescale 1:16 */
    CCPR1L = 31;                    /* hum duty 31 x 4 / 125 = about 25 % */
    CCP1CON = 0;                    /* hum off */
    T1CON = 0b00000001;             /* Timer1 on, Fosc/4 (1 us), T1OSCEN = 0
                                       (or RC0/RC1 stop working) */
    CCP2CON = 0b00001010;           /* CCP2: compare, software interrupt only
                                       (RC1 stays a motor pin) */
    PIR1bits.TMR2IF = 0;
    PIR2bits.CCP2IF = 0;
    INTCON = 0b01010000;            /* PEIE, INTE (GIE comes later) */
}

void main(void)
{
    uint8_t cause = reset_cause();

    setup();
    log_reset(cause);
    lcd_begin();
    lcd_show("CARECAROUSEL", "STARTING...");
    settings_load();                /* settings from EEPROM (defaults if blank) */
    ei();                           /* interrupts on */

    lid_open = LID_SW;              /* lid closed: lock it; open: ask to close */
    if (!lid_open)
        servo_lock();

#if !SIM_CARDS
    rfid_init();                    /* MFRC522 RFID reader */
#endif

    state = S_IDLE;
    if (ee_read(E_BUSY) == 1) {     /* reset while a dose was moving? */
        log_text("FAULT,RESET");    /* yes: never move again by ourselves */
        log_end();
        enter_fault();
    }
    if (!has_carer())               /* no carer card yet: setup mode */
        enter_setup();
    redraw = true;

    for (;;) {                      /* main loop: every job is short */
        CLRWDT();
        if (tick_10ms)
            timebase_10ms();
        second_jobs();
#if !TEMP_LM35
        dht_poll();                 /* DHT11 temperature reading */
#endif
        rx_poll();                  /* PC commands */
        card_poll();                /* RFID cards */
        key_poll();                 /* keypad */
        button_poll();              /* big button */
        lid_poll();                 /* lid switch and servo latch */
        state_run();                /* dose state machine */
    }
}
