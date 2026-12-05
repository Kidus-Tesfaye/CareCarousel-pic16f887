/*
 * cards.c - card taps and the card table in EEPROM
 *
 * Every 250 ms the reader is asked for a card. A card is known by its
 * 4-byte UID (unique ID). The EEPROM holds up to 4 cards, each as
 * (role, UID0, UID1, UID2, UID3); role 0 = empty, 1 = user, 2 = carer.
 *
 * In the simulation build there is no reader: the PC commands K,U and
 * K,C stand in for a user or carer card tap (fixed UIDs DE AD BE 01 and
 * DE AD BE 02).
 */
#include "carecarousel.h"

uint8_t uid[5];                     /* UID0-UID3 and the check byte */
static uint8_t last_uid[4];         /* the card seen last */
bool learn, learn_carer;            /* the PC asked to add the next card */
#if SIM_CARDS
bool sim_card, sim_carer;
uint8_t sim_key;
#endif

/* EEPROM address of card entry 0-3 */
static uint8_t card_addr(uint8_t entry)
{
    return (uint8_t)(E_CARDS + entry * 5);
}

/* Role of the card in uid[]: 0 = not stored. *entry = where it is. */
static uint8_t card_find(uint8_t *entry)
{
    for (uint8_t e = 0; e < 4; e++) {
        uint8_t a = card_addr(e);
        uint8_t role = ee_read(a);
        if (role == ROLE_NONE)
            continue;               /* empty entry */
        uint8_t i;
        for (i = 0; i < 4; i++)
            if (ee_read((uint8_t)(a + 1 + i)) != uid[i])
                break;
        if (i == 4) {               /* all four bytes match */
            *entry = e;
            return role;
        }
    }
    return ROLE_NONE;
}

/* Store uid[] with this role. Returns false when the table is full. */
static bool card_add(uint8_t role)
{
    uint8_t e;

    if (card_find(&e) == ROLE_NONE) {   /* new: take the first empty entry */
        for (e = 0; e < 4; e++)
            if (ee_read(card_addr(e)) == ROLE_NONE)
                break;
        if (e == 4)
            return false;
    }                               /* (already stored: update its role) */
    uint8_t a = card_addr(e);
    ee_write(a, role);
    for (uint8_t i = 0; i < 4; i++)
        ee_write((uint8_t)(a + 1 + i), uid[i]);
    return true;
}

/* Remove every card */
void card_clear(void)
{
    for (uint8_t e = 0; e < 4; e++)
        ee_write(card_addr(e), ROLE_NONE);
}

/* Is at least one carer card stored? */
bool has_carer(void)
{
    for (uint8_t e = 0; e < 4; e++)
        if (ee_read(card_addr(e)) == ROLE_CARER)
            return true;
    return false;
}

/* A carer card: start PIN entry (or keep the session going) */
static void carer_card(void)
{
    if (state == S_MENU) {          /* already in a session: extend it */
        t_sess = 60;
        return;
    }
    if (can_show())
        enter_pin();
}

/* The user's card: the key to the dose */
static void user_card(void)
{
    if (state == S_DUE) {
        start_dispense();
        return;
    }
    if (state != S_IDLE)
        return;
    log_event("EARLY");             /* tapped outside the window */
    if (day == last_day) {
        lcd_show("DOSE ALREADY", "TAKEN TODAY");
    } else {
        lcd_show("NOT YET", "");
        lcd_goto(2, 0);             /* "NEXT DOSE 08:00" */
        lcd_text("NEXT DOSE ");
        lcd_dose_time();
    }
    show_msg(S_IDLE);
}

/* Every 250 ms: is there a card? */
void card_poll(void)
{
    uint8_t entry;
    bool same = true;

    if (t_card)
        return;
    t_card = 25;
#if SIM_CARDS
    if (!sim_card)                  /* simulation: K,U or K,C was typed */
        return;
    sim_card = false;
    uid[0] = 0xDE;
    uid[1] = 0xAD;
    uid[2] = 0xBE;
    uid[3] = sim_carer ? 2 : 1;
#else
    if (!rfid_read_uid())
        return;
#endif
    /* A card is in uid[]: what does it mean now? (This is all in one
       function, not split further, to save a level of hardware stack.) */
    for (uint8_t i = 0; i < 4; i++)
        if (uid[i] != last_uid[i])
            same = false;
    if (same && t_same) {           /* the same card is still on the reader: */
        t_same = 15;                /* ignore it until it has gone 1.5 s */
        return;
    }
    for (uint8_t i = 0; i < 4; i++)
        last_uid[i] = uid[i];
    t_same = 15;

    if (learn) {                    /* the PC asked to add the next card */
        learn = false;
        if (card_add(learn_carer ? ROLE_CARER : ROLE_USER)) {
            log_text("CARD,SAVED,");
            tx_ch(learn_carer ? 'C' : 'U');
        } else {
            log_text("CARD,FULL");
        }
        log_end();
        redraw = true;
        return;
    }
    if (state == S_SETUP) {         /* no carer yet: this card becomes one */
        card_add(ROLE_CARER);
        log_text("CARD,CARER,SAVED");
        log_end();
        lcd_show("CARER CARD SAVED", "PIN IS 1234");
        show_msg(S_IDLE);
        return;
    }
    uint8_t role = card_find(&entry);
    if (role == ROLE_CARER) {
        carer_card();
    } else if (role == ROLE_USER) {
        user_card();
    } else {
        log_event("CARD,UNKNOWN");
        if (!can_show())
            return;
        lcd_show("UNKNOWN CARD", "");
        show_msg(state);
    }
}
