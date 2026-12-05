/*
 * carer.c - the carer: card, then PIN, then the menu
 *
 * A carer card starts PIN entry (enter_pin). Three wrong PINs lock the
 * keypad for 1 minute, then 2, 4, 8 and 16 minutes on later lockouts;
 * the level is kept in EEPROM, so a reset doesn't lift it. The right PIN
 * starts a session: the menu offers 1 = open the lid, 2 = refill (home
 * the carousel), D = done. 60 s without a key also ends the session.
 */
#include "carecarousel.h"

bool session;
static uint8_t pin_buf[4];          /* digits typed so far */
static uint8_t pin_pos;             /* how many */
static uint8_t pin_fails;           /* wrong PINs in a row */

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
    lcd_show("ENTER PIN  #=OK", "");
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
        lcd_show("ENTER PIN  #=OK", "");
        return;
    }
    if (key == '#') {               /* # checks */
        if (pin_pos != 4)
            return;                 /* not 4 digits yet */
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
        return;
    }
    if (key < '0' || key > '9' || pin_pos == 4)
        return;                     /* digits only, and 4 at most */
    pin_buf[pin_pos] = (uint8_t)key;
    lcd_goto(2, (uint8_t)(6 + pin_pos));
    pin_pos++;
    lcd_data('*');                  /* show a star, never the digit */
}

static void end_session(void)
{
    session = false;
    learn = false;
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
    if (learn)
        lcd_show("TAP THE NEW CARD", "");
    else if (locked)
        lcd_show("1 OPEN LID", "2 REFILL  D EXIT");
    else
        lcd_show("LID UNLOCKED", "2 REFILL  D EXIT");
}

/* A key in the carer menu */
void menu_key(char key)
{
    t_sess = 60;
    redraw = true;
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
