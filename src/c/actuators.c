/*
 * actuators.c - motor moves, the servo lid latch and the alarm hum
 *
 * The interrupt does the timing (one half-step every 2 ms, one servo
 * pulse every 20 ms); these functions only tell it what to do. Variables
 * the interrupt also uses are changed with interrupts off for a moment:
 * a 16-bit value is two bytes, and the interrupt must never see one new
 * byte and one old one.
 */
#include "carecarousel.h"

bool locked;

/* Start a move of n half-steps */
void set_steps(uint16_t n)
{
    di();
    steps = n;
    ei();
}

/* Is the carousel still moving? */
bool motor_busy(void)
{
    di();
    bool busy = (steps != 0);
    ei();
    return busy;
}

/* Send 50 pulses of "us" microseconds (1 s), then let the servo rest */
static void servo_move(uint16_t us)
{
    di();
    srv_pulse = us;
    srv_frames = 50;
    ei();
}

void servo_lock(void)
{
    locked = true;
    servo_move(SRV_LOCK);
    log_text("LID,LOCKED");
    log_end();
}

void servo_unlock(void)
{
    if (motor_busy())               /* never while the carousel is moving */
        return;
    locked = false;
    servo_move(SRV_UNLOCK);
    log_event("LID,UNLOCKED");
}

/* The alarm is a hum from the motor itself: CCP1 makes a 500 Hz PWM
   signal on RC2 (motor input IN3), only while the motor is stopped.
   t_hum (10 ms steps) switches it off again in timebase.c. */
static void hum(uint8_t ticks)
{
    t_hum = ticks;
    if (motor_busy())
        return;
    CCP1CON = 0b00001100;           /* CCP1 in PWM mode */
}

void chirp(void)                    /* 200 ms */
{
    hum(20);
}

void alarm(void)                    /* 1 s */
{
    hum(100);
}
