/*
 * storage.c - the data EEPROM: settings that survive a power cut
 *
 * The PIC16F887 has 256 bytes of data EEPROM. Reading takes one
 * instruction cycle; writing takes about 5 ms and needs an "unlock"
 * sequence (0x55 then 0xAA into EECON2) with interrupts off, so a stray
 * write can't happen by accident. Bytes 0x00-0x0E are covered by a
 * checksum in 0x0F: if it doesn't match at start-up, the settings are
 * damaged and safe defaults are written instead.
 */
#include "carecarousel.h"

/* Settings in RAM (copies of the EEPROM bytes) */
uint8_t dose_h, dose_m, pills, slot, last_day, lock_level;
uint16_t dose_minute;               /* dose time as minute of the day */

uint8_t ee_read(uint8_t addr)
{
    EEADR = addr;
    EECON1bits.EEPGD = 0;           /* data memory, not program memory */
    EECON1bits.RD = 1;
    return EEDATA;
}

void ee_write(uint8_t addr, uint8_t value)
{
    bool gie = INTCONbits.GIE;      /* remember whether interrupts were on */

    EEADR = addr;
    EEDATA = value;
    EECON1bits.EEPGD = 0;
    EECON1bits.WREN = 1;            /* allow writes */
    di();                           /* the unlock sequence needs them off */
    EECON2 = 0x55;
    EECON2 = 0xAA;
    EECON1bits.WR = 1;              /* start the write */
    if (gie)
        ei();
    EECON1bits.WREN = 0;
    while (EECON1bits.WR)           /* about 5 ms */
        CLRWDT();
}

/* 8-bit sum of EEPROM 0x00-0x0E, saved in 0x0F */
void ee_sum_save(void)
{
    uint8_t sum = 0;

    for (uint8_t a = 0; a < E_SUM; a++)
        sum += ee_read(a);
    ee_write(E_SUM, sum);
}

void dose_to_minutes(void)
{
    dose_minute = (uint16_t)(dose_h * 60u + dose_m);
}

/* Settings into RAM; defaults if the EEPROM is blank or damaged */
void settings_load(void)
{
    uint8_t sum = 0;

    for (uint8_t a = 0; a < E_SUM; a++)
        sum += ee_read(a);
    if (ee_read(E_MAGIC) != EE_MAGIC || sum != ee_read(E_SUM)) {
        /* safe defaults: not homed (slot 0), so no dose can move */
        ee_write(E_PIN + 0, '1');
        ee_write(E_PIN + 1, '2');
        ee_write(E_PIN + 2, '3');
        ee_write(E_PIN + 3, '4');
        ee_write(E_DOSEH, 8);
        ee_write(E_DOSEM, 0);
        ee_write(E_PILLS, 3);
        ee_write(E_SLOT, 0);
        ee_write(E_BUSY, 0);
        ee_write(E_LASTDAY, 0xFF);
        ee_write(E_LOCKLVL, 0);
        ee_write(0x0C, 0);
        ee_write(0x0D, 0);
        ee_write(0x0E, 0);
        ee_write(E_MAGIC, EE_MAGIC);
        ee_sum_save();
        card_clear();
        log_text("EEPROM,DEFAULTS");
        log_end();
    }
    dose_h = ee_read(E_DOSEH);
    dose_m = ee_read(E_DOSEM);
    pills = ee_read(E_PILLS);
    slot = ee_read(E_SLOT);
    last_day = ee_read(E_LASTDAY);
    lock_level = ee_read(E_LOCKLVL);
    dose_to_minutes();
    if (lock_level)                 /* a reset doesn't lift a PIN lockout */
        t_lock = 60;
}
