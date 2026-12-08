/*
 * inputs.c - keypad, big button, lid switch and the temperature
 * (DHT11 on the board, LM35 in the simulation)
 */
#include "carecarousel.h"

bool lid_open;
static bool heat, cold;             /* temperature alerts already raised */

/* =========================================================== keypad
   4x4 keypad: rows RD0-RD3, columns RB1-RB4 (PORTB pull-ups keep the
   columns high). To scan, one row at a time is made an output driving 0;
   a pressed key on that row pulls its column low. Idle rows are inputs,
   so two pressed keys can never short two outputs together. */
static const char KEYMAP[] = "123A456B789C*0#D";
static uint8_t kp_prev = 0xFF;      /* last scan result */
static bool kp_reported;            /* this press already reported */

/* Returns row x 4 + column of a pressed key, or 0xFF for none */
static uint8_t keypad_scan(void)
{
    uint8_t mask = 0b00001110;      /* row 0 output, rows 1-3 inputs */

    for (uint8_t row = 0; row < 4; row++) {
        TRISD = mask;               /* RD4-RD7 stay outputs (the LCD) */
        NOP(); NOP(); NOP(); NOP(); /* let the row settle */
        uint8_t cols = (uint8_t)(~PORTB & 0b00011110);  /* pressed = 1 */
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

/* Scan every 20 ms; report a key once, after two equal scans */
static char keypad_get(void)
{
    if (t_key)
        return 0;
    t_key = 2;
    uint8_t idx = keypad_scan();
    if (idx != kp_prev) {           /* changed: start debouncing again */
        kp_prev = idx;
        kp_reported = false;
        return 0;
    }
    if (kp_reported || idx == 0xFF)
        return 0;
    kp_reported = true;
    return KEYMAP[idx];
}

/* Keys: a digit while idle starts the carer's PIN entry (no card
   needed); then the PIN and the menu take the keys. Simulation build:
   # while a dose is due stands in for the user's card tap. */
void key_poll(void)
{
    char key;

#if SIM_CARDS
    if (sim_key) {                  /* simulation: a key typed as Y,k */
        key = (char)sim_key;
        sim_key = 0;
    } else
#endif
    {
        key = keypad_get();
        if (!key)
            return;
    }
    if (state == S_PIN)
        pin_key(key);
    else if (state == S_MENU)
        menu_key(key);
#if SIM_CARDS
    else if (state == S_DUE && key == '#')
        start_dispense();
#endif
    else if ((can_show() || state == S_SETUP) && key >= '0' && key <= '9') {
        enter_pin();                /* the first digit counts */
        if (state == S_PIN)
            pin_key(key);
    }
}

/* ======================================================= big button
   The interrupt times each press: a short press shows the next dose
   time, a press held for 2.5 s raises HELP. */
void button_poll(void)
{
    if (btn_help) {
        btn_help = false;
        log_event("HELP");
        alert = true;
        alarm();
        if (!can_show())            /* only replace the screen when safe */
            return;
        lcd_show("HELP SENT", "CARER INFORMED");
        show_msg(state);
        return;
    }
    if (btn_short) {
        btn_short = false;
        if (!can_show())
            return;
        lcd_goto(1, 0);             /* "NEXT DOSE 08:00 " */
        lcd_text("NEXT DOSE ");
        lcd_dose_time();
        lcd_data(' ');
        /* TOMORROW once today's dose is done or its window is over */
        lcd_line(2, (day == done_day || day == last_day) ? "TOMORROW" : "TODAY");
        show_msg(state);
    }
}

/* ======================================================== lid switch
   A change must last 300 ms (t_liddb) before it counts. Opening the lid
   while it is locked and no carer is logged in is a tamper alarm. */
void lid_poll(void)
{
    bool raw_open = LID_SW;

    if (raw_open == lid_open) {     /* no change */
        t_liddb = 3;
        /* relock: no carer, unlocked, lid closed */
        if (!session && !locked && !lid_open)
            servo_lock();
        return;
    }
    if (t_liddb)                    /* the change must last 300 ms */
        return;
    t_liddb = 3;
    lid_open = !lid_open;
    if (!lid_open) {
        log_text("LID,CLOSED");
        log_end();
        return;
    }
    log_text("LID,OPEN");
    log_end();
    if (!locked || session)         /* opened while unlocked: fine */
        return;
    log_event("TAMPER");            /* opened while locked: forced */
    alert = true;
    alarm();
    if (!can_show())
        return;
    lcd_show("TAMPER ALARM", "LID FORCED OPEN");
    show_msg(state);
}

/* ======================================================= temperature
   read_temp() runs once a second. HEAT and COLD alerts have 1 C of
   hysteresis so they don't flicker on and off at the limit. */
#if !TEMP_LM35
/* DHT11 on RA0, one wire with a 10k pull-up. Every DHT_PERIOD seconds
   the PIC pulls the line low for 20-30 ms (the start signal), then lets
   go. The DHT11 answers 80 us low, 80 us high, then sends 40 bits: each
   is 50 us low followed by 26-28 us high for a 0 or 70 us high for a 1.
   The bytes are humidity, humidity tenths, temperature, temperature
   tenths and a check byte (the sum of the other four).

   Timer0 counts 1 us steps (its prescaler belongs to the watchdog) and
   times each high pulse. The bits are only microseconds apart, so the
   interrupt is off for the 5 ms the reading takes. That is why it waits
   while the motor turns, a servo pulse is due or the IR sensor is watched:
   those need the interrupt. The cost: up to 2 lost Timer2 ticks (4 ms of
   clock) per reading, and a PC command typed at that moment may be lost. */
bool temp_ok;                       /* temp_c holds a good reading */
static bool dht_busy;               /* the start signal is being sent */
static bool dht_new;                /* a new reading for read_temp() */
static uint8_t dht_sec = DHT_PERIOD - 2;    /* first reading 2 s after start */
static uint8_t dht_fails;           /* failed readings in a row */
static uint8_t dht_data[5];

/* Receive the answer to the start signal; interrupts must be off */
static bool dht_read(void)
{
    DHT_TRIS = 1;                   /* let go: the pull-up takes it high */
    TMR0 = 0;
    while (DHT_PIN)                 /* the DHT11 answers within 20-40 us */
        if (TMR0 > 100) return false;
    TMR0 = 0;
    while (!DHT_PIN)                /* 80 us low */
        if (TMR0 > 150) return false;
    TMR0 = 0;
    while (DHT_PIN)                 /* 80 us high */
        if (TMR0 > 150) return false;
    /* The work between two bits must fit in the 50 us low gap, so it is
       kept short: two plain loops, and no shifts by a variable amount. */
    for (uint8_t n = 0; n < 5; n++) {
        uint8_t b = 0;
        for (uint8_t bit = 8; bit; bit--) {
            TMR0 = 0;
            while (!DHT_PIN)        /* 50 us low before each bit */
                if (TMR0 > 150) return false;
            TMR0 = 0;
            while (DHT_PIN)         /* the high pulse: its length is the bit */
                if (TMR0 > 150) return false;
            uint8_t us = TMR0;
            b = (uint8_t)(b << 1);
            if (us > 48)            /* 0 = 26-28 us, 1 = 70 us */
                b |= 1;
        }
        dht_data[n] = b;
    }
    return true;
}

/* Main loop: once the start signal has lasted 20 ms, read the answer */
void dht_poll(void)
{
    if (!dht_busy || t_dht)
        return;
    dht_busy = false;
    di();
    if (steps || srv_frames || SERVO || ir_window) {
        DHT_TRIS = 1;               /* busy: skip this reading */
        ei();
        return;
    }
    bool ok = dht_read();
    DHT_TRIS = 1;
    ei();
    if (ok && dht_data[0] != 0 &&   /* (humidity 0: the line stayed low) */
        (uint8_t)(dht_data[0] + dht_data[1] + dht_data[2] + dht_data[3]) == dht_data[4]) {
        temp_c = dht_data[2];       /* whole degrees */
        temp_ok = true;
        dht_fails = 0;
        dht_new = true;
        return;
    }
    if (dht_fails < 3 && ++dht_fails == 3) {    /* 3 bad readings in a row */
        temp_ok = false;
        alert = true;
        log_text("TEMP,ERR");
        log_end();
    }
}
#endif

void read_temp(void)
{
#if !TEMP_LM35
    if (++dht_sec >= DHT_PERIOD) {  /* time for a reading: start signal */
        dht_sec = 0;
        DHT_PIN = 0;                /* latch 0 first, then drive the pin */
        DHT_TRIS = 0;
        t_dht = 3;                  /* 20-30 ms; the DHT11 needs 18 ms */
        dht_busy = true;
    }
    if (!dht_new)                   /* check the alerts after each reading */
        return;
    dht_new = false;
#else
    /* LM35 on AN0: 10 mV per C. The ADC gives 5 V / 1024 = 4.88 mV per
       step, so T = ADC x 0.488 = (ADC x 125 + 128) / 256 (the + 128
       rounds). Average 16 readings to steady it. */
    uint16_t sum = 0;

    for (uint8_t i = 0; i < 16; i++) {
        ADCON0bits.GO_nDONE = 1;    /* start a conversion */
        while (ADCON0bits.GO_nDONE)
            continue;
        sum += (uint16_t)((ADRESH << 8) | ADRESL);
    }
    sum >>= 4;                      /* average of 16 */
    if (sum >= 512)                 /* above 2.5 V is not an LM35 reading */
        temp_c = 249;
    else
        temp_c = (uint8_t)((sum * 125u + 128u) >> 8);
#endif

    if (!heat) {
        if (temp_c >= HEAT_C) {
            heat = true;
            alert = true;
            log_text("HEAT,");
            tx_num(temp_c);
            tx_ch('C');
            log_end();
        }
    } else if (temp_c < HEAT_C - 1) {
        heat = false;
    }
    if (!cold) {
        if (temp_c <= COLD_C) {
            cold = true;
            alert = true;
            log_text("COLD,");
            tx_num(temp_c);
            tx_ch('C');
            log_end();
        }
    } else if (temp_c > COLD_C + 1) {
        cold = false;
    }
}
