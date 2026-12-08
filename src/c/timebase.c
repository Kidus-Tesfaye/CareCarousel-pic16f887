/*
 * timebase.c - the 10 ms jobs, the clock, the LEDs and once-a-second jobs
 *
 * The interrupt sets tick_10ms every 10 ms. The main loop then calls
 * timebase_10ms(), which counts the countdown timers down and keeps the
 * time of day. Counting here, not in the interrupt, keeps the interrupt
 * short.
 */
#include "carecarousel.h"

/* Clock. day: 0 = Monday ... 6 = Sunday */
uint8_t sec, minute, hour, day;
uint16_t minute_of_day;             /* 0-1439, compared with the dose time */
bool clock_ok;                      /* the carer has set the time (menu 3) */
bool fast_clock;                    /* demo: 1 s counts as 1 minute */
uint8_t done_day = 0xFF;            /* weekday whose dose window is handled */
uint8_t temp_c;                     /* temperature, C */

/* Countdown timers (0 = finished) */
uint8_t t_key, t_msg, t_card = 25, t_hum;   /* 10 ms steps */
uint8_t t_ir, t_same, t_liddb;              /* 100 ms steps */
uint8_t t_sess;                             /* 1 s steps */
uint16_t t_lock;                            /* 1 s steps */
#if !TEMP_LM35
uint8_t t_dht;                              /* 10 ms steps */
#endif

static uint8_t div10 = 10;          /* 10 ms -> 100 ms */
static uint8_t tick100 = 10;        /* 100 ms -> 1 s */
static uint8_t t_tlog = 10;         /* minutes until the next TEMP line */
static bool second_flag, minute_flag;

void timebase_10ms(void)
{
    tick_10ms = false;
    if (t_key) t_key--;
    if (t_msg) t_msg--;
    if (t_card) t_card--;
    if (t_hum && --t_hum == 0)      /* end of a hum burst */
        CCP1CON = 0;
#if !TEMP_LM35
    if (t_dht) t_dht--;
#endif

    if (--div10)
        return;
    div10 = 10;                     /* ---- every 100 ms ---- */
    if (t_ir) t_ir--;
    if (t_same) t_same--;
    if (t_liddb) t_liddb--;
    /* green blinks at 1 Hz while a dose is due; red stays on while an
       alert is open */
    LED_G = (state == S_DUE && tick100 >= 6);
    LED_R = alert;

    if (--tick100)
        return;
    tick100 = 10;                   /* ---- every second ---- */
    second_flag = true;
    if (t_sess) t_sess--;
    if (t_lock) t_lock--;           /* PIN lockout countdown */

    if (!fast_clock) {              /* fast demo clock: 1 s = 1 minute */
        if (++sec < 60)
            return;
        sec = 0;
    }
    minute_flag = true;             /* ---- every minute ---- */
    minute++;
    minute_of_day++;
    if (minute < 60)
        return;
    minute = 0;
    if (++hour < 24)
        return;
    hour = 0;                       /* midnight */
    minute_of_day = 0;
    if (++day == 7)
        day = 0;
}

/* Once a second: temperature and screen; once a minute: chirp and log */
void second_jobs(void)
{
    if (!second_flag)
        return;
    second_flag = false;
    read_temp();
    redraw = true;
    if (!minute_flag)
        return;
    minute_flag = false;
    if (state == S_DUE)             /* a short chirp each minute while due */
        chirp();
    if (--t_tlog)                   /* temperature log every 10 minutes */
        return;
    t_tlog = 10;
#if !TEMP_LM35
    if (!temp_ok) {                 /* no good DHT11 reading */
        log_text("TEMP,ERR");
        log_end();
        return;
    }
#endif
    log_text("TEMP,");
    tx_num(temp_c);
    tx_ch('C');
    log_end();
}
