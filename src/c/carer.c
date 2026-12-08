/*
 * carer.c - the carer: card, then PIN, then the menu
 *
 * A carer card, or simply typing a digit on the keypad, starts PIN
 * entry (enter_pin). The PIN is checked as soon as the 4th digit is
 * typed (no # needed); * clears. Three wrong PINs lock the
 * keypad for 1 minute, then 2, 4, 8 and 16 minutes on later lockouts;
 * the level is kept in EEPROM, so a reset doesn't lift it. The right PIN
 * starts a session: the menu offers 1 = open the lid, 2 = refill (home
 * the carousel), 3 = set the clock, 4 = set the dose time (both typed as
 * HHMM, accepted on the 4th digit), D = done. 60 s without a key also
 * ends the session.
 */
#include "carecarousel.h"

bool session;
static uint8_t pin_buf[4];          /* digits typed so far */
static uint8_t pin_pos;             /* how many */
static uint8_t pin_fails;           /* wrong PINs in a row */
static uint8_t set_mode;            /* menu: 0, SET_CLOCK or SET_DOSE */
#define SET_CLOCK 1
#define SET_DOSE  2

/* Called when a carer card is tapped */
void enter_pin(void)
{
    if (t_lock) {                   /* still locked out */
        lcd_show("PIN LOCKED", "TRY AGAIN LATER");
        show_msg(state);
        return;
    }
    next_state = state;             /* where to go back to without a session */
    t_sess = 30;                    /* 30 s to type the PIN */
    state = S_PIN;
    pin_pos = 0;
    lcd_show("ENTER PIN", "      ____ *=CLR");
}

/* ---- PIN: no PIN in time: back where we were ---- */
void st_pin(void)
{
    if (t_sess)
        return;
    state = next_state;
    redraw = true;
}

static void start_session(void)
{
    session = true;
    alert = false;                  /* the carer has seen the alerts */
    t_sess = 60;
    log_event("CARER,IN");
    state = S_MENU;
    redraw = true;
}

/* A wrong PIN; the third in a row starts a lockout */
static void pin_bad(void)
{
    pin_pos = 0;
    pin_fails++;
    log_text("PINFAIL");            /* PINFAIL,MON,1422,1 */
    log_dt();
    tx_ch(',');
    tx_num(pin_fails);
    log_end();
    if (pin_fails < 3) {
        lcd_show("WRONG PIN", "");
        return;
    }
    pin_fails = 0;                  /* lockout: 60 s x 2^level (1 to 16 min) */
    t_lock = (uint16_t)(60u << lock_level);
    if (lock_level != 4)
        lock_level++;               /* the next lockout is twice as long */
    ee_write(E_LOCKLVL, lock_level);    /* saved, so a reset keeps it */
    ee_sum_save();
    log_event("LOCKOUT");
    alarm();
    lcd_show("PIN LOCKED", "TRY AGAIN LATER");
    show_msg(next_state);
}

/* A key while the PIN is asked for */
void pin_key(char key)
{
    t_sess = 30;
    if (key == '*') {               /* * clears */
        pin_pos = 0;
        lcd_show("ENTER PIN", "      ____ *=CLR");
        return;
    }
    if (key < '0' || key > '9')
        return;                     /* digits only */
    if (pin_pos == 0)               /* a fresh try (e.g. after WRONG PIN) */
        lcd_show("ENTER PIN", "      ____ *=CLR");
    pin_buf[pin_pos] = (uint8_t)key;
    lcd_goto(2, (uint8_t)(6 + pin_pos));
    pin_pos++;
    lcd_data('*');                  /* show a star, never the digit */
    if (pin_pos == 4) {             /* the 4th digit: check at once */
        for (uint8_t i = 0; i < 4; i++) {
            if (ee_read((uint8_t)(E_PIN + i)) != pin_buf[i]) {
                pin_bad();
                return;
            }
        }
        pin_fails = 0;              /* the right PIN */
        if (lock_level) {
            lock_level = 0;
            ee_write(E_LOCKLVL, 0);
            ee_sum_save();
        }
        start_session();
    }
}

static void end_session(void)
{
    session = false;
    learn = false;
    set_mode = 0;
    log_event("CARER,OUT");
    state = S_IDLE;                 /* the lid locks itself once it is closed */
    redraw = true;
    if (!has_carer()) {             /* every carer card removed: setup again */
        state = S_SETUP;
        lcd_show("SETUP: TAP THE", "CARER CARD");
    }
}

/* ---- MENU: the carer session ---- */
void st_menu(void)
{
    if (t_sess == 0) {              /* 60 s without a key ends the session */
        end_session();
        return;
    }
    if (!redraw)
        return;
    redraw = false;
    if (set_mode)                   /* typing a time: keep that screen */
        return;
    if (learn)
        lcd_show("TAP THE NEW CARD", "");
    else
        lcd_show(locked ? "1LID 2FILL 3CLK" : "OPEN 2FILL 3CLK",
                 "4DOSE     D EXIT");
}

/* Start typing a time (menu 3 = the clock, 4 = the dose time) */
static void time_start(uint8_t mode)
{
    set_mode = mode;
    pin_pos = 0;
    lcd_show(mode == SET_CLOCK ? "CLOCK NOW HH:MM" : "DOSE TIME HH:MM",
             "__:__     *=BACK");
    lcd_goto(2, 0);
}

/* A digit of the time: the 4th one sets it */
static void time_key(char key)
{
    if (key == '*') {               /* back to the menu */
        set_mode = 0;
        return;
    }
    if (key < '0' || key > '9')
        return;
    pin_buf[pin_pos] = (uint8_t)(key - '0');
    lcd_goto(2, (uint8_t)(pin_pos < 2 ? pin_pos : pin_pos + 1));
    lcd_data(key);
    if (++pin_pos < 4)
        return;
    uint8_t h = (uint8_t)(pin_buf[0] * 10 + pin_buf[1]);
    uint8_t m = (uint8_t)(pin_buf[2] * 10 + pin_buf[3]);
    uint8_t mode = set_mode;
    set_mode = 0;
    if (h >= 24 || m >= 60) {
        lcd_show("NOT A TIME", "USE 00:00-23:59");
        show_msg(S_MENU);
        return;
    }
    if (mode == SET_CLOCK) {
        hour = h;
        minute = m;
        sec = 0;
        minute_of_day = (uint16_t)(h * 60u + m);
        clock_ok = true;
        log_event("TIME");
        lcd_show("CLOCK SET", "");
    } else {
        dose_h = h;
        ee_write(E_DOSEH, h);
        dose_m = m;
        ee_write(E_DOSEM, m);
        ee_sum_save();
        dose_to_minutes();
        log_event("DOSETIME");
        lcd_show("DOSE TIME SET", "");
    }
    show_msg(S_MENU);
}

/* A key in the carer menu */
void menu_key(char key)
{
    t_sess = 60;
    redraw = true;
    if (set_mode) {                 /* typing a time */
        time_key(key);
        return;
    }
    if (key == '3' || key == '4') {
        time_start(key == '3' ? SET_CLOCK : SET_DOSE);
        return;
    }
    if (key == '1') {               /* 1 = open the lid */
        servo_unlock();
    } else if (key == 'D') {        /* D = done */
        end_session();
    } else if (key == '2') {        /* 2 = refill: home with the lid closed */
        if (lid_open) {
            lcd_show("CLOSE THE LID", "THEN PRESS 2");
            show_msg(S_MENU);
            return;
        }
        home_ok = false;
        motor_done = false;
        homing = true;
        CCP1CON = 0;                /* no hum while stepping */
        set_steps(HOME_STEPS);      /* at most one full turn */
        lcd_show("HOMING...", "PLEASE WAIT");
        state = S_HOME;
    }
}

/* ---- HOME: turning until the home switch closes ---- */
void st_home(void)
{
    if (!motor_done)
        return;
    motor_done = false;
    t_sess = 60;
    if (!home_ok) {
        log_text("FAULT,HOME");
        log_end();
        lcd_show("HOME NOT FOUND", "CHECK SENSOR");
        show_msg(S_MENU);
        return;
    }
    slot = 1;                       /* the blank is over the hole:
                                       compartment 1 is next */
    ee_write(E_SLOT, 1);
    ee_write(E_BUSY, 0);
    ee_sum_save();
    log_text("REFILL,OK");
    log_end();
    lcd_show("REFILL DONE", "NEXT: SLOT 1");
    show_msg(S_MENU);
}
