/*
 * isr.c - the interrupt service routine
 *
 * Four interrupt sources share one routine. The PIC jumps here whenever
 * an enabled flag is set; the routine checks each flag in turn, handles
 * it and clears it. Nothing in here waits, and nothing here calls a
 * function, so the interrupt only ever uses one level of the PIC's
 * 8-level hardware stack.
 *
 *   CCP2IF  Timer1 reached CCPR2: end the servo pulse
 *   RCIF    a byte arrived on the USART: put it in the ring buffer
 *   INTF    RB0 fell: the big button was pressed
 *   TMR2IF  every 2 ms: IR sampling, 10 ms tick, button timing,
 *           servo frame (every 20 ms), one stepper half-step
 */
#include "carecarousel.h"

/* Variables shared with the main loop (declared in carecarousel.h) */
volatile uint8_t  rx_buf[16];
volatile uint8_t  rx_head, rx_tail;
volatile uint16_t steps;
volatile bool     homing, home_ok, motor_done;
volatile bool     ir_window, ir_seen;
volatile bool     tick_10ms, btn_short, btn_help;
volatile uint8_t  srv_frames;
volatile uint16_t srv_pulse;

/* Variables only the interrupt uses */
static bool    coils_on;            /* stepper coils energised */
static uint8_t phase = 4;           /* half-step phase 0-7; every stop of
                                       512 steps leaves only IN3 on */
static uint8_t div5 = 5;            /* 2 ms ticks per 10 ms */
static uint8_t srv_div = 10;        /* 2 ms ticks per 20 ms servo frame */
static bool    btn_down;            /* timing a button press */
static uint8_t btn_hold;            /* how long, in 10 ms steps */

/* Half-step pattern for IN1-IN4: one coil, then two, then the next one.
   It is kept in RAM (not "const") on purpose: reading a table in program
   memory would need a function call inside the interrupt. */
static uint8_t half_step[8] = { 0x01, 0x03, 0x02, 0x06, 0x04, 0x0C, 0x08, 0x09 };

void __interrupt() isr(void)
{
    TP1 = 1;                        /* probe: high while the ISR runs */

    /* ---- servo pulse end: Timer1 reached CCPR2 (checked first) ---- */
    if (PIR2bits.CCP2IF) {
        PIR2bits.CCP2IF = 0;
        SERVO = 0;
    }

    /* ---- USART receive: copy each byte into the ring buffer ---- */
    while (PIR1bits.RCIF) {         /* the receiver can hold two bytes */
        if (RCSTAbits.OERR) {       /* overrun: restart the receiver */
            RCSTAbits.CREN = 0;
            RCSTAbits.CREN = 1;
        }
        if (RCSTAbits.FERR) {       /* framing error: read and drop it */
            (void)RCREG;
            continue;
        }
        uint8_t c = RCREG;
        uint8_t next = (uint8_t)((rx_head + 1) & 0x0F);
        if (next != rx_tail) {      /* full? then drop this byte */
            rx_buf[rx_head] = c;
            rx_head = next;
        }
    }

    /* ---- RB0/INT: the big button was pressed (falling edge) ---- */
    if (INTCONbits.INTF) {
        INTCONbits.INTF = 0;
        if (!btn_down) {            /* already timing a press: a bounce */
            btn_down = true;
            btn_hold = 0;
        }
    }

    /* ---- Timer2: every 2 ms ---- */
    if (PIR1bits.TMR2IF) {
        PIR1bits.TMR2IF = 0;

        /* IR pill sensor, at the bottom where the pills land: while the
           dispense window is open, any blocked sample means the pills
           fell. No counting. */
        if (ir_window && IR_IN == 0)
            ir_seen = true;

        /* 10 ms tick for the main loop, and button timing */
        if (--div5 == 0) {
            div5 = 5;
            tick_10ms = true;
            if (btn_down) {
                if (BUTTON) {                   /* released */
                    btn_down = false;
                    /* held at least 30 ms (not a bounce) and shorter
                       than HELP: a short press */
                    if (btn_hold >= 3 && btn_hold < HELP_TICKS)
                        btn_short = true;
                } else {                        /* still held */
                    if (btn_hold != 255)
                        btn_hold++;
                    if (btn_hold == HELP_TICKS)
                        btn_help = true;        /* held long enough: HELP */
                }
            }
        }

        /* Servo: every 20 ms start a pulse while one is due. Timer1
           counts 1 us steps from 0; CCP2 interrupts at srv_pulse. */
        if (--srv_div == 0) {
            srv_div = 10;
            if (srv_frames) {
                srv_frames--;
                T1CONbits.TMR1ON = 0;           /* stop Timer1 to write it */
                TMR1 = 0;
                CCPR2 = srv_pulse;
                PIR2bits.CCP2IF = 0;
                T1CONbits.TMR1ON = 1;
                SERVO = 1;                      /* pulse starts */
            }
        }

        /* Stepper: one half-step per tick while steps remain */
        if (steps == 0) {
            if (coils_on) {                     /* finished: release coils */
                PORTC &= 0xF0;                  /* RC0-RC3 only */
                coils_on = false;
                homing = false;
                motor_done = true;
            }
        } else if (homing && HOME_SW == 0) {    /* found home: stop here */
            steps = 0;
            homing = false;
            home_ok = true;
            coils_on = true;                    /* next tick releases them */
        } else {
            phase = (phase + 1) & 0x07;
            /* write RC0-RC3, keep RC4-RC7 (servo, probe, USART) */
            PORTC = (uint8_t)((PORTC & 0xF0) | half_step[phase]);
            coils_on = true;
            steps--;
        }
    }

    TP1 = 0;
}
