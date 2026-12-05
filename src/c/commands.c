/*
 * commands.c - commands from the PC (9600 baud, 8N1, one per line)
 *
 *   always:          T,hhmmss,d  set the clock, d = 1 (Monday) to 7 (Sunday)
 *                    S           status line
 *                    F           fast demo clock on/off (1 s = 1 minute)
 *   carer session:   D,hhmm      dose time
 *                    N,n         pills per dose (1-9)
 *                    P,nnnn      new PIN
 *                    LU / LC     the next card tapped is a user / carer card
 *                    X           remove every card
 *   simulation only: K,U / K,C   tap the user / carer card
 *                    Y,k         press keypad key k
 *
 * Every command answers with a log line: OK, ERR (badly formed) or
 * DENIED (needs a carer session), or its own line (TIME, STATUS, FAST).
 */
#include "carecarousel.h"

/* Two digits at line[i] as a number 0-99 */
static uint8_t get2(const uint8_t *line, uint8_t i)
{
    uint8_t tens = (uint8_t)(line[i] - '0');
    return (uint8_t)(tens * 10 + (line[i + 1] - '0'));
}

static void reply(const char *s)
{
    log_text(s);
    log_end();
}

/* T,hhmmss,d */
static void cmd_time(const uint8_t *line, uint8_t len)
{
    if (len != 10) { reply("ERR"); return; }
    uint8_t h = get2(line, 2);
    uint8_t m = get2(line, 4);
    uint8_t s = get2(line, 6);
    uint8_t d = (uint8_t)(line[9] - '1');   /* 0-6 */
    if (h >= 24 || m >= 60 || s >= 60 || d >= 7) {
        reply("ERR");
        return;
    }
    day = d;
    sec = s;
    minute = m;
    hour = h;
    minute_of_day = (uint16_t)(h * 60u + m);
    clock_ok = true;
    redraw = true;
    log_event("TIME");
}

/* S: STATUS,MON,0741,<slot>,<dose>,<pills>,<temp>C,<lid>
   (<temp> is -- while the DHT11 has no good reading) */
static void cmd_status(void)
{
    log_text("STATUS");
    log_dt();
    tx_ch(',');
    tx_num(slot);
    tx_ch(',');
    tx_2dig(dose_h);
    tx_2dig(dose_m);
    tx_ch(',');
    tx_num(pills);
    tx_ch(',');
#if !TEMP_LM35
    if (!temp_ok) {                 /* no good DHT11 reading: "--C" */
        tx_ch('-');
        tx_ch('-');
    } else
#endif
    tx_num(temp_c);
    tx_ch('C');
    tx_ch(',');
    /* L = locked, U = unlocked, O = lid open */
    tx_ch(lid_open ? 'O' : (locked ? 'L' : 'U'));
    log_end();
}

/* D,hhmm */
static void cmd_dose(const uint8_t *line, uint8_t len)
{
    if (len != 6) { reply("ERR"); return; }
    uint8_t h = get2(line, 2);
    uint8_t m = get2(line, 4);
    if (h >= 24 || m >= 60) { reply("ERR"); return; }
    dose_h = h;
    ee_write(E_DOSEH, h);
    dose_m = m;
    ee_write(E_DOSEM, m);
    ee_sum_save();
    dose_to_minutes();
    reply("OK");
}

/* N,n */
static void cmd_pills(const uint8_t *line)
{
    uint8_t n = (uint8_t)(line[2] - '1');   /* 0-8 for 1-9 pills */
    if (n >= 9) { reply("ERR"); return; }
    pills = (uint8_t)(n + 1);
    ee_write(E_PILLS, pills);
    ee_sum_save();
    reply("OK");
}

/* P,nnnn */
static void cmd_pin(const uint8_t *line, uint8_t len)
{
    if (len != 6) { reply("ERR"); return; }
    for (uint8_t i = 2; i < 6; i++)         /* all four must be digits */
        if (line[i] < '0' || line[i] > '9') { reply("ERR"); return; }
    for (uint8_t i = 0; i < 4; i++)
        ee_write((uint8_t)(E_PIN + i), line[2 + i]);
    ee_sum_save();
    reply("OK");
}

/* LU / LC */
static void cmd_learn(const uint8_t *line)
{
    if (line[1] == 'C')
        learn_carer = true;
    else if (line[1] == 'U')
        learn_carer = false;
    else { reply("ERR"); return; }
    learn = true;
    redraw = true;
    t_sess = 60;
    reply("OK");
}

void do_command(uint8_t *line, uint8_t len)
{
    switch (line[0]) {
    case 'T': cmd_time(line, len); return;
    case 'S': cmd_status(); return;
    case 'F':
        fast_clock = !fast_clock;
        log_text("FAST,");
        tx_ch(fast_clock ? '1' : '0');
        log_end();
        return;
#if SIM_CARDS
    case 'K':                       /* K,U or K,C: a pretend card tap */
        sim_carer = (line[2] == 'C');
        sim_card = true;
        return;
    case 'Y':                       /* Y,k: a pretend key press */
        sim_key = line[2];
        return;
#endif
    case 'D': case 'N': case 'P': case 'L': case 'X':
        if (!session) {             /* from here on: carer session only */
            reply("DENIED");
            return;
        }
        break;
    default:
        reply("ERR");
        return;
    }
    switch (line[0]) {
    case 'D': cmd_dose(line, len); break;
    case 'N': cmd_pills(line); break;
    case 'P': cmd_pin(line, len); break;
    case 'L': cmd_learn(line); break;
    default:                        /* 'X' */
        card_clear();
        reply("OK");
        break;
    }
}
