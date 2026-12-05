/*
 * dispenser.c - the dose state machine
 *
 * state_run() is called on every pass of the main loop. It runs the
 * routine for the current state; each routine either does nothing yet
 * (waiting) or moves to the next state.
 *
 *   IDLE --dose time--> DUE --user card--> MOVE --motor done--> CHECK
 *     ^                  |                                        |
 *     |                  +--30 min, no card: MISSED               |
 *     +-------------------- 3 s later: pills counted <------------+
 *                                 (none counted: FAULT, carer needed)
 *
 * The carer states (PIN, MENU, HOME) are in carer.c.
 */
#include "carecarousel.h"

uint8_t state, next_state;
bool redraw;
bool alert;

/* Can a message replace the screen now? Only in IDLE, DUE or FAULT:
   never in the middle of a PIN entry, the menu or a move. */
bool can_show(void)
{
    return state == S_IDLE || state == S_DUE || state == S_FAULT;
}

/* Hold a message for 2.5 s, then go to state "then" */
void show_msg(uint8_t then)
{
    next_state = then;
    t_msg = 250;
    state = S_MSG;
}

void enter_fault(void)
{
    state = S_FAULT;
    alert = true;
    alarm();
    redraw = true;
}

void enter_setup(void)
{
    state = S_SETUP;
    lcd_show("SETUP: TAP THE", "CARER CARD");
}

static bool slot_loaded(void)       /* compartments 1-7 hold pills */
{
    return slot >= 1 && slot <= 7;
}

/* Is the time inside the dose window (up to WINDOW_MIN after it)? */
static bool in_window(void)
{
    if (minute_of_day < dose_minute)
        return false;               /* before the dose time */
    return minute_of_day - dose_minute < WINDOW_MIN;
}

/* May a dose start now? */
static bool dose_due(void)
{
    if (!clock_ok) return false;    /* time unknown: hold every dose */
    if (!slot_loaded()) return false;
    if (day == last_day) return false;  /* at most one dose a day */
    if (day == done_day) return false;  /* today's window already handled */
    return in_window();
}

/* ---- IDLE: between doses ---- */
static void st_idle(void)
{
    if (dose_due()) {
        state = S_DUE;
        log_event("DUE");
        chirp();
        redraw = true;
        return;
    }
    if (!redraw)
        return;
    redraw = false;
    if (!clock_ok) {
        lcd_show("SET THE CLOCK", "FROM THE PC");   /* hold all doses */
        return;
    }
    if (!slot_loaded()) {
        lcd_show("REFILL NEEDED", "CARER INFORMED");
        return;
    }
    lcd_goto(1, 0);                 /* "NEXT DOSE 08:00 " */
    lcd_text("NEXT DOSE ");
    lcd_dose_time();
    lcd_data(' ');
    lcd_goto(2, 0);                 /* "NOW 07:41  T 24C" */
    lcd_text("NOW ");
    lcd_2dig(hour);
    lcd_data(':');
    lcd_2dig(minute);
    lcd_text("  T ");
#if !TEMP_LM35
    if (!temp_ok)                   /* no good DHT11 reading: "T --C" */
        lcd_text("--");
    else
#endif
    lcd_2dig(temp_c);
    lcd_data('C');
}

/* ---- DUE: waiting for the user's card ---- */
static void st_due(void)
{
    if (!in_window()) {             /* window over: MISSED */
        done_day = day;
        log_event("MISSED");
        alert = true;
        alarm();
        lcd_show("DOSE MISSED", "CARER INFORMED");
        show_msg(S_IDLE);
        return;
    }
    if (!redraw)
        return;
    redraw = false;
    lcd_show("TAP YOUR CARD", "FOR YOUR PILLS");
}

/* The user's card in the window: turn one slot, with the IR window open */
void start_dispense(void)
{
    if (lid_open) {                 /* interlock: never move with the lid open */
        lcd_show("CLOSE THE LID", "");
        show_msg(S_DUE);
        return;
    }
    /* Write-ahead: record the dose in EEPROM before the motor moves, so
       a reset in the middle can never give a second dose. */
    last_day = day;
    ee_write(E_LASTDAY, day);
    ee_write(E_BUSY, 1);
    ee_sum_save();

    CCP1CON = 0;                    /* no hum while stepping */
    t_hum = 0;
    ir_count = 0;
    ir_ticks = 0;
    ir_run = 0;
    ir_blocked = false;
    ir_window = true;               /* set last, after the counters */
    motor_done = false;
    set_steps(SLOT_STEPS);
    lcd_show("DISPENSING...", "PLEASE WAIT");
    state = S_MOVE;
}

/* ---- MOVE: the carousel is turning ---- */
static void st_move(void)
{
    if (!motor_done)
        return;
    motor_done = false;
    t_ir = 30;                      /* watch the beam 3 s more */
    state = S_CHECK;
}

/* ---- CHECK: the move is over; did pills fall? ---- */
static void st_check(void)
{
    if (t_ir)
        return;
    ir_window = false;
    done_day = day;
    slot++;                         /* that compartment is used */
    ee_write(E_SLOT, slot);
    ee_write(E_BUSY, 0);            /* the move is complete */
    ee_sum_save();

    if (ir_count == 0) {            /* nothing passed the beam */
        log_event("FAULT,EMPTY");
        enter_fault();
        return;
    }
    log_text("DISP");               /* DISP,MON,0803,3,3 */
    log_dt();
    tx_ch(',');
    tx_num(ir_count);
    tx_ch(',');
    tx_num(pills);
    log_end();
    lcd_line(1, "TAKE YOUR PILLS");
    lcd_goto(2, 0);                 /* "COUNTED 03 OF 03" */
    lcd_text("COUNTED ");
    lcd_2dig(ir_count);
    lcd_text(" OF ");
    lcd_2dig(pills);
    show_msg(S_IDLE);
}

void state_run(void)
{
    switch (state) {
    case S_IDLE:  st_idle();  break;
    case S_DUE:   st_due();   break;
    case S_MOVE:  st_move();  break;
    case S_CHECK: st_check(); break;
    case S_FAULT:                   /* locked until a carer logs in */
        if (redraw) {
            redraw = false;
            lcd_show("SEE YOUR CARER", "DOSE PROBLEM");
        }
        break;
    case S_PIN:   st_pin();   break;
    case S_MENU:  st_menu();  break;
    case S_HOME:  st_home();  break;
    case S_MSG:                     /* hold the message, then move on */
        if (t_msg == 0) {
            state = next_state;
            redraw = true;
        }
        break;
    default:                        /* S_SETUP waits for a card */
        break;
    }
}
