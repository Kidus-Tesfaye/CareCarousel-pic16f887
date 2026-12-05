; =========================================================================
; CareCarousel - once-a-day medication dispenser for older adults
; ELE3614 Microcontroller Systems portfolio (HCT)
;
; Designed to work with pic-as (XC8 v2.32 or later; built with v4.00)
; PIC used is the PIC16F887 on its 4 MHz internal oscillator
; (Fosc = 4 MHz, Fcy = 1 MHz, so one instruction takes 1 us)
; Layout follows the course activity codes (Nabil Karami, HCT 2023)
;
; How it works
;   - The elderly user taps their RFID card in the dose window: the
;     carousel turns one slot (512 half-steps) and that compartment's
;     pills slide down past the IR sensor, which checks they fell.
;   - The carer taps their card and enters the PIN on the keypad:
;     1 = unlock the lid (servo), 2 = refill (home the carousel).
;   - The big button: hold about 2.5 s = HELP; short press = next dose.
;   - The PC (USART, 9600 8N1) sets the clock and receives a log.
;     Every log line ends in *hh, the XOR of all its characters.
;
; Pin map
;   RA0/AN0  LM35 temperature        RB0/INT  big button (HELP), to GND
;   RA1      green LED (DOSE READY)  RB1-RB4  keypad columns C1-C4
;   RA2      red LED (ALERT)         RB5      home switch, 0 = at home
;   RA3      RFID MISO (TTL input)   RC0-RC3  ULN2003 IN1-IN4 (stepper)
;   RA4      IR sensor, 0 = pill     RC2      also CCP1 PWM (alarm hum)
;   RA5      lid switch, 1 = open    RC4      servo signal (lid latch)
;   RA6      RFID SCK  (divider)     RC5      TP1: high while the ISR runs
;   RA7      RFID MOSI (divider)     RC6/RC7  USART TX / RX
;   RD0-RD3  keypad rows R1-R4       RE0/RE1  LCD RS / E
;   RD4-RD7  LCD D4-D7               RE2      RFID chip select (SDA pin)
;
; Interrupts
;   CCP2   Timer1 compare: ends each servo pulse
;   RCIF   USART receive: byte into a 16-byte ring buffer
;   INTF   RB0 falling edge: button pressed
;   TMR2IF every 2 ms: IR sampling, 10 ms tick, button timing,
;          servo frame (every 20 ms), one stepper half-step
;
; Build:
;   pic-as -mcpu=16F887 -mdfp=<DFP>/xc8 -xassembler-with-cpp
;          carecarousel.asm -o carecarousel.hex
;   add -DSIM_CARDS=1 for the simulation build, where the serial
;   commands K,U / K,C stand in for card taps and Y,k for key k
;   (SimulIDE and MPLAB SIM have no RFID reader). Never flash the
;   simulation build into the real device: it is a back door.
; =========================================================================

    #include <xc.inc>

#ifndef SIM_CARDS
#define SIM_CARDS 0
#endif

; CONFIG1
  CONFIG  FOSC = INTRC_NOCLKOUT ; internal oscillator, RA6/RA7 are I/O
  CONFIG  WDTE = ON             ; watchdog on (about 2.1 s, see WDTCON)
  CONFIG  PWRTE = ON            ; power-up timer on
  CONFIG  MCLRE = ON            ; MCLR pin is reset (R1 10k + button)
  CONFIG  CP = OFF              ; turn CP and CPD on in the final build
  CONFIG  CPD = OFF             ; so the PIN can't be read out
  CONFIG  BOREN = ON            ; brown-out reset on
  CONFIG  IESO = OFF
  CONFIG  FCMEN = OFF
  CONFIG  LVP = OFF             ; RB3 is a keypad column

; CONFIG2
  CONFIG  BOR4V = BOR40V        ; brown-out reset at 4.0 V
  CONFIG  WRT = OFF

; ------------------------------------------------------------------ pins
 #define LED_G     RA1
 #define LED_R     RA2
 #define RC_MISO   RA3
 #define IR_IN     RA4
 #define LID_SW    RA5
 #define RC_SCK    RA6
 #define RC_MOSI   RA7
 #define BUTTON    RB0
 #define HOME_SW   RB5
 #define SERVO     RC4
 #define TP1       RC5          ; test point: high while the ISR runs
 #define LCD_RS    RE0
 #define LCD_E     RE1
 #define RC_NSS    RE2

; ------------------------------------------------------------- constants
SLOT_HI     EQU 2           ; 512 half-steps per slot = 0x0200
HOME_HI     EQU 0x10        ; homing: at most one turn = 0x1000
WINDOW_MIN  EQU 30          ; dose window, minutes
HELP_TICKS  EQU 250         ; button held 250 x 10 ms = 2.5 s -> HELP
IR_ON_N     EQU 1           ; blocked samples (2 ms each) start a pill
IR_OFF_N    EQU 2           ; clear samples end it
SRV_LOCK    EQU 1000        ; servo pulse 1.0 ms (1 us per Timer1 count)
SRV_UNLOCK  EQU 2000        ; servo pulse 2.0 ms: calibrate both
HEAT_C      EQU 30          ; HEAT alert at 30 C, clears below 29 C
COLD_C      EQU 15          ; COLD alert at 15 C, clears above 16 C
EE_MAGIC    EQU 0xC7

; states
S_IDLE      EQU 0
S_DUE       EQU 1
S_MOVE      EQU 2
S_CHECK     EQU 3
S_FAULT     EQU 4
S_PIN       EQU 5
S_MENU      EQU 6
S_HOME      EQU 7
S_MSG       EQU 8
S_SETUP     EQU 9

; EEPROM map
E_MAGIC     EQU 0x00
E_PIN       EQU 0x01        ; 4 ASCII digits, 0x01-0x04
E_DOSEH     EQU 0x05
E_DOSEM     EQU 0x06
E_PILLS     EQU 0x07
E_SLOT      EQU 0x08        ; next compartment 1-7, 8 = empty, 0 = not homed
E_BUSY      EQU 0x09        ; 1 = a dose was moving (write-ahead)
E_LASTDAY   EQU 0x0A        ; weekday of the last dose, 0xFF = none
E_LOCKLVL   EQU 0x0B        ; PIN lockout level 0-4
E_SUM       EQU 0x0F        ; checksum of 0x00-0x0E
E_CARDS     EQU 0x10        ; 4 cards x (role, 4 UID bytes), 0x10-0x23

; ----------------------------------------------------------- RAM, bank 0
FLAGS       EQU 0x20
 #define F_10MS     FLAGS,0
 #define F_REDRAW   FLAGS,1
 #define F_COILS    FLAGS,2
 #define F_MOVED    FLAGS,3
 #define F_HOMING   FLAGS,4
 #define F_HOMEOK   FLAGS,5
 #define F_MINUTE   FLAGS,6
 #define F_SECOND   FLAGS,7
FLAGS2      EQU 0x21
 #define F_IRWIN    FLAGS2,0
 #define F_IRBLK    FLAGS2,1
 #define F_CLKOK    FLAGS2,2
 #define F_FAST     FLAGS2,3
 #define F_SESSION  FLAGS2,4
 #define F_LOCKED   FLAGS2,5
 #define F_ALERT    FLAGS2,6
 #define F_LEARN    FLAGS2,7
FLAGS3      EQU 0x22
 #define F_BTNDN    FLAGS3,0
 #define F_SHORT    FLAGS3,1
 #define F_HELP     FLAGS3,2
 #define F_LIDOPEN  FLAGS3,3
 #define F_LEARNC   FLAGS3,4
 #define F_SIMCARD  FLAGS3,5
 #define F_SIMC     FLAGS3,6
 #define F_RELOCK   FLAGS3,7
STEPS_LO    EQU 0x23
STEPS_HI    EQU 0x24
PHASE       EQU 0x25
DIV5        EQU 0x26
BTN_HOLD    EQU 0x27
SRV_DIV     EQU 0x28
SRV_FRAMES  EQU 0x29
SRV_HI      EQU 0x2A
SRV_LO      EQU 0x2B
IR_RUN      EQU 0x2C
IR_COUNT    EQU 0x2D
IR_TICKS    EQU 0x2E
RX_HEAD     EQU 0x2F
TICK100     EQU 0x30
SEC         EQU 0x31
MIN         EQU 0x32
HOUR        EQU 0x33
DAY         EQU 0x34        ; 0 = Monday ... 6 = Sunday
MOD_LO      EQU 0x35        ; minute of the day, 0-1439
MOD_HI      EQU 0x36
T_KEY       EQU 0x37        ; 10 ms countdowns
T_MSG       EQU 0x38
T_HUM       EQU 0x39
T_CARD      EQU 0x3A
DIV10       EQU 0x3B        ; 10 ms -> 100 ms
T_IR        EQU 0x3C        ; 100 ms countdowns
T_SAME      EQU 0x3D
T_LIDDB     EQU 0x3E
T_SESS      EQU 0x3F        ; 1 s countdowns
T_LOCK_LO   EQU 0x40
T_LOCK_HI   EQU 0x41
STATE       EQU 0x42
NEXT_STATE  EQU 0x43
SLOT        EQU 0x44
DOSE_H      EQU 0x45
DOSE_M      EQU 0x46
PILLS       EQU 0x47
DOSE_MLO    EQU 0x48        ; dose time as minute of the day
DOSE_MHI    EQU 0x49
LAST_DAY    EQU 0x4A
DONE_DAY    EQU 0x4B
PIN_POS     EQU 0x4C
PIN_FAILS   EQU 0x4D
LOCK_LEVEL  EQU 0x4E
TEMP_C      EQU 0x4F
AD_LO       EQU 0x50
AD_HI       EQU 0x51
AC_LO       EQU 0x52
AC_HI       EQU 0x53
BC_LO       EQU 0x54
BC_HI       EQU 0x55
D_HUND      EQU 0x56
D_TENS      EQU 0x57
D_ONES      EQU 0x58
KEY         EQU 0x59
KP_PREV     EQU 0x5A
KP_DB       EQU 0x5B
KP_ROW      EQU 0x5C
KP_MASK     EQU 0x5D
KP_COLS     EQU 0x5E
KP_IDX      EQU 0x5F
CSUM        EQU 0x60
RX_TAIL     EQU 0x61
LINE_LEN    EQU 0x62
CARD_ROLE   EQU 0x63
CARD_SLOT   EQU 0x64
STEP_TMP    EQU 0x65
SPI_OUT     EQU 0x66
SPI_IN      EQU 0x67
SPI_CNT     EQU 0x68
RC_REG      EQU 0x69
RC_WAIT     EQU 0x6A
LCD_TEMP    EQU 0x6B
NUM_TMP     EQU 0x6C
CNT         EQU 0x6D
SIM_KEY     EQU 0x6E
T_TLOG      EQU 0x6F        ; minutes until the next TEMP log line

; ----------------------------------------------------------- RAM, bank 1
RX_BUF      EQU 0xA0        ; 16-byte receive ring, 0xA0-0xAF
RXLINE        EQU 0xB0        ; one received line, 0xB0-0xC3
LINE_MAX    EQU 20
UID         EQU 0xC4        ; card UID 4 bytes + BCC, 0xC4-0xC8
LAST_UID    EQU 0xC9        ; 0xC9-0xCC
PIN_BUF     EQU 0xCD        ; 0xCD-0xD0

; ------------------------------------------------ RAM, common (any bank)
W_TEMP      EQU 0x70
STATUS_TEMP EQU 0x71
PCLATH_TEMP EQU 0x72
FSR_TEMP    EQU 0x73
STRL        EQU 0x74        ; string pointer in program memory
STRH        EQU 0x75
A1          EQU 0x76        ; delay counters (course style)
A2          EQU 0x77
A3          EQU 0x78
TMP         EQU 0x79
EE_ADR      EQU 0x7A
EE_VAL      EQU 0x7B
TMP2        EQU 0x7C
FLAGS4      EQU 0x7D
 #define F_HEAT     FLAGS4,0
 #define F_COLD     FLAGS4,1
 #define F_SOUND    FLAGS4,2
ISR_TMP     EQU 0x7E
LID_LAST    EQU 0x7F

; ---------------------------------------------------------------- macros
SETSTR MACRO S                  ; point STRH:STRL at a string
    MOVLW   HIGH(S)
    MOVWF   STRH
    MOVLW   LOW(S)
    MOVWF   STRL
    ENDM

SHOW MACRO S1, S2               ; two-line LCD message
    SETSTR  S1
    CALL    LCD_LINE1
    SETSTR  S2
    CALL    LCD_LINE2
    ENDM

LOG MACRO S                     ; start a log line with string S
    CALL    LOG_START
    SETSTR  S
    CALL    TX_STR
    ENDM

; ---- program-memory pages ----
; CALL and GOTO hold 11 address bits; the top two come from PCLATH<4:3>.
; Rule in this file: code always runs with PCLATH pointing at its own
; page. Page 0 calls pages 1 and 3 with pic-as's FCALL (it sets PCLATH,
; calls, and sets PCLATH back to page 0). Pages 1 and 3 call page 0 with
; the macros below: pic-as's FCALL is NOT used there, because it always
; sets PCLATH back to page 0, which breaks the next jump in page 1 or 3.
CALLP0 MACRO R                  ; from page 1: call a page-0 routine
    BCF     PCLATH,3            ; page 0
    CALL    R
    BSF     PCLATH,3            ; back to page 1
    ENDM

CALL3P0 MACRO R                 ; from page 3: call a page-0 routine
    BCF     PCLATH,3            ; page 0
    BCF     PCLATH,4
    CALL    R
    BSF     PCLATH,3            ; back to page 3
    BSF     PCLATH,4
    ENDM

FSHOW MACRO S1, S2              ; SHOW, from page 1
    SETSTR  S1
    CALLP0  LCD_LINE1
    SETSTR  S2
    CALLP0  LCD_LINE2
    ENDM

FLOG MACRO S                    ; LOG, from page 1
    CALLP0  LOG_START
    SETSTR  S
    CALLP0  TX_STR
    ENDM

FLOG3 MACRO S                   ; LOG, from page 3
    CALL3P0 LOG_START
    SETSTR  S
    CALL3P0 TX_STR
    ENDM

FEE_PUT MACRO A, V              ; EEPROM[A] = V, from page 1
    MOVLW   V
    MOVWF   EE_VAL
    MOVLW   A
    CALLP0  EE_WRITE
    ENDM

PSECT CARECODE,CLASS=CODE,DELTA=2,ABS ; this line is required in pic-as

    ORG     0               ; reset vector
    GOTO    MAIN

; =========================================================================
; Interrupt service routine. Nothing in here waits.
; =========================================================================
    ORG     4               ; interrupt vector
    MOVWF   W_TEMP          ; save W, STATUS, PCLATH and FSR
    SWAPF   STATUS,W
    CLRF    STATUS          ; bank 0
    MOVWF   STATUS_TEMP
    MOVF    PCLATH,W
    MOVWF   PCLATH_TEMP
    CLRF    PCLATH
    MOVF    FSR,W
    MOVWF   FSR_TEMP
    BSF     TP1             ; probe: high while the ISR runs

    ; ---- servo pulse end: Timer1 reached CCPR2 (checked first) ----
    BTFSS   CCP2IF
    GOTO    ISR_RX
    BCF     CCP2IF
    BCF     SERVO

    ; ---- USART receive: copy each byte into the ring buffer ----
ISR_RX:
    BTFSS   RCIF
    GOTO    ISR_INT
    BTFSS   OERR            ; overrun: restart the receiver
    GOTO    ISR_RX_FE
    BCF     CREN
    BSF     CREN
ISR_RX_FE:
    BTFSS   FERR            ; framing error: read and drop the byte
    GOTO    ISR_RX_OK
    MOVF    RCREG,W
    GOTO    ISR_RX
ISR_RX_OK:
    MOVF    RCREG,W
    MOVWF   ISR_TMP
    MOVF    RX_HEAD,W       ; FSR = RX_BUF + head
    ADDLW   RX_BUF
    MOVWF   FSR
    BCF     STATUS,7        ; IRP = 0: banks 0 and 1
    MOVF    ISR_TMP,W
    MOVWF   INDF
    INCF    RX_HEAD,W       ; head = (head + 1) AND 15
    ANDLW   0x0F
    XORWF   RX_TAIL,W       ; full? then drop this byte
    BTFSC   ZERO
    GOTO    ISR_RX
    XORWF   RX_TAIL,W
    MOVWF   RX_HEAD
    GOTO    ISR_RX          ; the FIFO can hold a second byte

    ; ---- RB0/INT: button pressed (falling edge) ----
ISR_INT:
    BTFSS   INTF
    GOTO    ISR_T2
    BCF     INTF
    BTFSC   F_BTNDN         ; already timing a press: ignore bounce
    GOTO    ISR_T2
    BSF     F_BTNDN
    CLRF    BTN_HOLD

    ; ---- Timer2: every 2 ms ----
ISR_T2:
    BTFSS   TMR2IF
    GOTO    ISR_EXIT
    BCF     TMR2IF

    ; IR pill sensor: count pills inside the dispense window
    BTFSS   F_IRWIN
    GOTO    ISR_IR_DONE
    BTFSC   F_IRBLK
    GOTO    ISR_IR_IN
    BTFSC   IR_IN           ; beam clear: nothing new
    GOTO    ISR_IR_RESET
    INCF    IR_RUN,F        ; one more blocked sample
    MOVLW   IR_ON_N
    SUBWF   IR_RUN,W        ; C = 1 when IR_RUN >= IR_ON_N
    BTFSS   CARRY
    GOTO    ISR_IR_DONE
    BSF     F_IRBLK         ; a pill has arrived: count it
    INCF    IR_COUNT,F
    GOTO    ISR_IR_RESET
ISR_IR_IN:
    INCF    IR_TICKS,F      ; blocked time, in 2 ms ticks
    BTFSS   IR_IN           ; still blocked: keep waiting
    GOTO    ISR_IR_RESET
    INCF    IR_RUN,F        ; one more clear sample
    MOVLW   IR_OFF_N
    SUBWF   IR_RUN,W
    BTFSS   CARRY
    GOTO    ISR_IR_DONE
    BCF     F_IRBLK         ; the pill has passed
ISR_IR_RESET:
    CLRF    IR_RUN
ISR_IR_DONE:

    ; 10 ms tick for the main loop, and button timing
    DECFSZ  DIV5,F
    GOTO    ISR_SERVO
    MOVLW   5
    MOVWF   DIV5
    BSF     F_10MS
    BTFSS   F_BTNDN
    GOTO    ISR_SERVO
    BTFSC   BUTTON          ; released?
    GOTO    ISR_BTN_UP
    INCFSZ  BTN_HOLD,W      ; still held: count up, stop at 255
    MOVWF   BTN_HOLD
    MOVF    BTN_HOLD,W
    XORLW   HELP_TICKS
    BTFSC   ZERO
    BSF     F_HELP          ; held long enough: HELP
    GOTO    ISR_SERVO
ISR_BTN_UP:
    BCF     F_BTNDN
    MOVLW   3               ; held at least 30 ms (not a bounce)
    SUBWF   BTN_HOLD,W
    BTFSS   CARRY
    GOTO    ISR_SERVO
    MOVLW   HELP_TICKS      ; and shorter than HELP: short press
    SUBWF   BTN_HOLD,W
    BTFSS   CARRY
    BSF     F_SHORT

    ; servo: every 10 ticks (20 ms) start a pulse while one is due
ISR_SERVO:
    DECFSZ  SRV_DIV,F
    GOTO    ISR_STEP
    MOVLW   10
    MOVWF   SRV_DIV
    MOVF    SRV_FRAMES,F    ; 0 = servo resting
    BTFSC   ZERO
    GOTO    ISR_STEP
    DECF    SRV_FRAMES,F
    BCF     TMR1ON          ; stop Timer1 while writing it
    CLRF    TMR1H
    CLRF    TMR1L
    MOVF    SRV_HI,W        ; pulse width in 1 us counts
    MOVWF   CCPR2H
    MOVF    SRV_LO,W
    MOVWF   CCPR2L
    BCF     CCP2IF
    BSF     TMR1ON
    BSF     SERVO           ; pulse starts

    ; stepper: one half-step per tick while steps remain
ISR_STEP:
    MOVF    STEPS_LO,W
    IORWF   STEPS_HI,W
    BTFSS   ZERO
    GOTO    ISR_MOVE
    BTFSS   F_COILS         ; finished: release the coils once
    GOTO    ISR_EXIT
    MOVLW   0xF0            ; clear RC0-RC3 only (RC4 is the servo)
    ANDWF   PORTC,F
    BCF     F_COILS
    BCF     F_HOMING        ; (also when homing gave up without home)
    BSF     F_MOVED
    GOTO    ISR_EXIT
ISR_MOVE:
    BTFSS   F_HOMING
    GOTO    ISR_DOSTEP
    BTFSC   HOME_SW         ; home switch low = at home
    GOTO    ISR_DOSTEP
    CLRF    STEPS_LO        ; found home: stop here
    CLRF    STEPS_HI
    BCF     F_HOMING
    BSF     F_HOMEOK
    BSF     F_COILS         ; next tick releases the coils
    GOTO    ISR_EXIT
ISR_DOSTEP:
    INCF    PHASE,F
    MOVLW   0x07
    ANDWF   PHASE,F         ; phase = (phase + 1) AND 7
    ; half-step pattern, computed instead of a table lookup so the ISR
    ; needs no CALL (one less hardware-stack level). Phase 0-7 gives
    ; 01 03 02 06 04 0C 08 09: one coil (1 << phase/2), plus the next
    ; coil on odd phases.
    MOVLW   00000001B       ; coil k = phase/2: 1, 2, 4 or 8
    BTFSC   PHASE,1
    MOVLW   00000010B
    BTFSS   PHASE,2
    GOTO    ISR_COIL
    MOVLW   00000100B
    BTFSC   PHASE,1
    MOVLW   00001000B
ISR_COIL:
    MOVWF   STEP_TMP
    BTFSS   PHASE,0         ; odd phase: add the next coil
    GOTO    ISR_PORT
    BCF     CARRY
    RLF     STEP_TMP,W      ; next coil = coil << 1 ...
    BTFSC   STEP_TMP,3      ; ... or IN1 after IN4
    MOVLW   00000001B
    IORWF   STEP_TMP,F
ISR_PORT:                   ; write RC0-RC3, keep RC4-RC7
    MOVF    PORTC,W
    ANDLW   0xF0
    IORWF   STEP_TMP,W
    MOVWF   PORTC
    BSF     F_COILS
    MOVLW   1               ; 16-bit decrement
    SUBWF   STEPS_LO,F
    BTFSS   CARRY
    DECF    STEPS_HI,F

ISR_EXIT:
    BCF     TP1
    MOVF    FSR_TEMP,W
    MOVWF   FSR
    MOVF    PCLATH_TEMP,W
    MOVWF   PCLATH
    SWAPF   STATUS_TEMP,W
    MOVWF   STATUS
    SWAPF   W_TEMP,F
    SWAPF   W_TEMP,W
    RETFIE

; =========================================================================
; Start-up
; =========================================================================
MAIN:
    ; why did we reset? read before anything clears the flags
    CLRF    ISR_TMP         ; 0 = MCLR button (or other)
    BANKSEL PCON
    MOVLW   2
    BTFSS   nBOR
    MOVWF   ISR_TMP         ; 2 = brown-out
    MOVLW   1
    BTFSS   nPOR
    MOVWF   ISR_TMP         ; 1 = power-on
    BSF     nPOR
    BSF     nBOR
    BANKSEL PORTA
    MOVLW   3
    BTFSS   nTO
    MOVWF   ISR_TMP         ; 3 = watchdog time-out

    CALL    SETUP
    CALL    LOG_RESET       ; RESET,<cause>, READY (before the ISR can
                            ; reuse ISR_TMP)
    CALL    LCD_BEGIN
    SHOW    S_TITLE, S_START
    FCALL    EE_LOAD    ; settings from EEPROM (defaults if blank)
    BSF     GIE             ; interrupts on

    BCF     F_LIDOPEN       ; lid closed: lock it; open: ask to close
    BTFSC   LID_SW
    BSF     F_LIDOPEN
    BTFSS   F_LIDOPEN
    CALL    SERVO_LOCK

#if SIM_CARDS == 0
    FCALL    RC_INIT    ; MFRC522 RFID reader
#endif

    MOVLW   S_IDLE
    MOVWF   STATE
    MOVLW   E_BUSY          ; reset while a dose was moving?
    CALL    EE_READ
    XORLW   1
    BTFSS   ZERO
    GOTO    BOOT_CARDS
    LOG     S_FAULTRST      ; yes: never move again by ourselves
    CALL    LOG_END
    CALL    ENTER_FAULT
BOOT_CARDS:
    FCALL    HAS_CARER    ; no carer card yet: setup mode
    BTFSC   ZERO
    CALL    ENTER_SETUP
    BSF     F_REDRAW

; =========================================================================
; Main loop: every job is short and non-blocking
; =========================================================================
LOOP:
    CLRWDT
    BTFSC   F_10MS
    CALL    TICK_10MS
    CALL    SEC_JOBS
    CALL    RX_POLL         ; PC commands
    CALL    CARD_POLL       ; RFID cards
    CALL    KEY_POLL        ; keypad
    CALL    BTN_POLL        ; big button
    CALL    LID_POLL        ; lid switch and servo latch
    CALL    STATE_RUN       ; dose state machine
    GOTO    LOOP

; =========================================================================
; Set-up (course style), 4 MHz internal oscillator
; =========================================================================
SETUP:
    CLRF    PORTA
    CLRF    PORTB
    CLRF    PORTC
    CLRF    PORTD           ; keypad row latches stay 0
    CLRF    PORTE
    BSF     RC_NSS          ; RFID not selected
    BANKSEL OSCCON          ; bank 1
    MOVLW   01100000B       ; 4 MHz internal oscillator
    MOVWF   OSCCON
    MOVLW   00111001B       ; RA0 RA3 RA4 RA5 in, RA1 RA2 RA6 RA7 out
    MOVWF   TRISA
    MOVLW   11111111B       ; PORTB all inputs
    MOVWF   TRISB
    MOVLW   10000000B       ; RC7 = RX in, the rest out
    MOVWF   TRISC
    MOVLW   00001111B       ; keypad rows idle as inputs, LCD out
    MOVWF   TRISD
    CLRF    TRISE           ; RE0-RE2 out
    MOVLW   11111111B
    MOVWF   WPUB            ; weak pull-ups on PORTB
    CLRWDT
    MOVLW   00001000B       ; pull-ups on, INT on falling edge,
    MOVWF   OPTION_REG      ; prescaler to the watchdog at 1:1
    MOVLW   124             ; Timer2: 125 x 16 us = 2 ms
    MOVWF   PR2
    MOVLW   25              ; 9600 baud at 4 MHz with BRGH = 1
    MOVWF   SPBRG
    CLRF    SPBRGH
    MOVLW   00100100B       ; TXEN, BRGH
    MOVWF   TXSTA
    MOVLW   10000000B       ; ADC right-justified, VDD/VSS reference
    MOVWF   ADCON1
    BSF     TMR2IE
    BSF     RCIE
    BSF     CCP2IE
    BANKSEL ANSEL           ; bank 3
    MOVLW   00000001B       ; only AN0 is analog
    MOVWF   ANSEL
    CLRF    ANSELH
    BANKSEL WDTCON          ; bank 2
    MOVLW   00010110B       ; watchdog 1:65536, about 2.1 s
    MOVWF   WDTCON
    BANKSEL PORTA           ; bank 0
    MOVLW   10010000B       ; SPEN, CREN
    MOVWF   RCSTA
    MOVLW   01000001B       ; ADC Fosc/8 (TAD = 2 us), AN0, on
    MOVWF   ADCON0
    MOVLW   00000110B       ; Timer2 on, prescale 1:16
    MOVWF   T2CON
    MOVLW   31              ; hum duty 31 x 4 / 125 = about 25 %
    MOVWF   CCPR1L
    CLRF    CCP1CON         ; hum off
    MOVLW   00000001B       ; Timer1 on, Fosc/4 (1 us), T1OSCEN = 0
    MOVWF   T1CON           ; (or RC0/RC1 stop working)
    MOVLW   00001010B       ; CCP2: compare, software interrupt only
    MOVWF   CCP2CON         ; (RC1 stays a motor pin)

    MOVLW   0x20            ; clear bank 0 RAM 0x20-0x6F
    MOVWF   FSR
    BCF     STATUS,7
SU_CLR:
    CLRF    INDF
    INCF    FSR,F
    MOVLW   0x70
    XORWF   FSR,W
    BTFSS   ZERO
    GOTO    SU_CLR
    CLRF    FLAGS4

    MOVLW   5
    MOVWF   DIV5
    MOVLW   10
    MOVWF   SRV_DIV
    MOVWF   DIV10
    MOVWF   TICK100
    MOVWF   T_TLOG
    MOVLW   4               ; every stop leaves only IN3 on
    MOVWF   PHASE
    MOVLW   0xFF
    MOVWF   KP_PREV
    MOVWF   DONE_DAY
    MOVLW   25
    MOVWF   T_CARD
    BCF     TMR2IF
    BCF     CCP2IF
    MOVLW   01010000B       ; PEIE, INTE (GIE comes later)
    MOVWF   INTCON
    RETURN

; =========================================================================
; Time base
; =========================================================================
TICK_10MS:
    BCF     F_10MS
    MOVF    T_KEY,F
    BTFSS   ZERO
    DECF    T_KEY,F
    MOVF    T_MSG,F
    BTFSS   ZERO
    DECF    T_MSG,F
    MOVF    T_CARD,F
    BTFSS   ZERO
    DECF    T_CARD,F
    MOVF    T_HUM,F         ; end of a hum burst
    BTFSC   ZERO
    GOTO    TK_100
    DECFSZ  T_HUM,F
    GOTO    TK_100
    CLRF    CCP1CON
TK_100:
    DECFSZ  DIV10,F
    RETURN
    MOVLW   10              ; every 100 ms
    MOVWF   DIV10
    MOVF    T_IR,F
    BTFSS   ZERO
    DECF    T_IR,F
    MOVF    T_SAME,F
    BTFSS   ZERO
    DECF    T_SAME,F
    MOVF    T_LIDDB,F
    BTFSS   ZERO
    DECF    T_LIDDB,F
    BCF     LED_G           ; green blinks at 1 Hz while a dose is due
    MOVF    STATE,W
    XORLW   S_DUE
    BTFSS   ZERO
    GOTO    TK_RED
    MOVLW   6
    SUBWF   TICK100,W
    BTFSC   CARRY
    BSF     LED_G
TK_RED:
    BCF     LED_R           ; red stays on while an alert is open
    BTFSC   F_ALERT
    BSF     LED_R
    DECFSZ  TICK100,F
    RETURN
    MOVLW   10              ; every second
    MOVWF   TICK100
    BSF     F_SECOND
    MOVF    T_SESS,F
    BTFSS   ZERO
    DECF    T_SESS,F
    MOVF    T_LOCK_LO,W     ; PIN lockout countdown (16 bits)
    IORWF   T_LOCK_HI,W
    BTFSC   ZERO
    GOTO    TK_CLOCK
    MOVLW   1
    SUBWF   T_LOCK_LO,F
    BTFSS   CARRY
    DECF    T_LOCK_HI,F
TK_CLOCK:
    BTFSC   F_FAST          ; fast demo clock: 1 s counts as 1 min
    GOTO    TK_MIN
    INCF    SEC,F
    MOVLW   60
    XORWF   SEC,W
    BTFSS   ZERO
    RETURN
    CLRF    SEC
TK_MIN:
    BSF     F_MINUTE
    INCF    MIN,F
    INCF    MOD_LO,F
    BTFSC   ZERO
    INCF    MOD_HI,F
    MOVLW   60
    XORWF   MIN,W
    BTFSS   ZERO
    RETURN
    CLRF    MIN
    INCF    HOUR,F
    MOVLW   24
    XORWF   HOUR,W
    BTFSS   ZERO
    RETURN
    CLRF    HOUR            ; midnight
    CLRF    MOD_LO
    CLRF    MOD_HI
    INCF    DAY,F
    MOVLW   7
    XORWF   DAY,W
    BTFSC   ZERO
    CLRF    DAY
    RETURN

SEC_JOBS:                   ; once a second: temperature, screen, minute jobs
    BTFSS   F_SECOND
    RETURN
    BCF     F_SECOND
    CALL    READ_TEMP
    CALL    TEMP_CHECK
    BSF     F_REDRAW
    BTFSS   F_MINUTE
    RETURN
    BCF     F_MINUTE
    MOVF    STATE,W         ; a short chirp each minute while due
    XORLW   S_DUE
    BTFSC   ZERO
    CALL    CHIRP
    DECFSZ  T_TLOG,F        ; temperature log every 10 minutes
    RETURN
    MOVLW   10
    MOVWF   T_TLOG
    LOG     S_TEMPEQ
    MOVF    TEMP_C,W
    CALL    TX_NUM
    MOVLW   'C'
    CALL    TX_CH
    GOTO    LOG_END

CHIRP:                      ; 200 ms hum, only while the motor is idle
    MOVLW   20
    GOTO    HUM
ALARM:                      ; 1 s hum
    MOVLW   100
HUM:
    MOVWF   T_HUM
    MOVF    STEPS_LO,W
    IORWF   STEPS_HI,W
    BTFSS   ZERO
    RETURN
    MOVLW   00001100B       ; CCP1 PWM on RC2 (motor IN3): 500 Hz
    MOVWF   CCP1CON
    RETURN

; =========================================================================
; Dose state machine (called every pass of the main loop)
; =========================================================================
STATE_RUN:
    MOVF    STATE,W
    XORLW   S_IDLE
    BTFSC   ZERO
    GOTO    ST_IDLE
    MOVF    STATE,W
    XORLW   S_DUE
    BTFSC   ZERO
    GOTO    ST_DUE
    MOVF    STATE,W
    XORLW   S_MOVE
    BTFSC   ZERO
    GOTO    ST_MOVE
    MOVF    STATE,W
    XORLW   S_CHECK
    BTFSC   ZERO
    GOTO    ST_CHECK
    MOVF    STATE,W
    XORLW   S_FAULT
    BTFSC   ZERO
    GOTO    ST_FAULT
    MOVF    STATE,W
    XORLW   S_PIN
    BTFSC   ZERO
    GOTO    XP0_1
    MOVF    STATE,W
    XORLW   S_MENU
    BTFSC   ZERO
    GOTO    XP0_2
    MOVF    STATE,W
    XORLW   S_HOME
    BTFSC   ZERO
    GOTO    XP0_3
    MOVF    STATE,W
    XORLW   S_MSG
    BTFSC   ZERO
    GOTO    ST_MSG
    RETURN                  ; S_SETUP waits for a card

; ---- IDLE: between doses ----
ST_IDLE:
    CALL    DOSE_DUE        ; W = 1 when a dose may start now
    IORLW   0
    BTFSS   ZERO
    GOTO    START_DUE
    BTFSS   F_REDRAW
    RETURN
    BCF     F_REDRAW
    BTFSC   F_CLKOK
    GOTO    SI_SLOT
    SHOW    S_SETCLK, S_FROMPC  ; clock lost: hold all doses
    RETURN
SI_SLOT:
    MOVLW   1               ; slots 1-7 are loaded; 0 or 8: refill
    SUBWF   SLOT,W
    SUBLW   6               ; C = 1 when SLOT - 1 <= 6
    BTFSC   CARRY
    GOTO    SI_DRAW
    SHOW    S_REFILL, S_CARERINF
    RETURN
SI_DRAW:
    CALL    LCD_LIN1        ; "NEXT DOSE 08:00 "
    SETSTR  S_NEXTDOSE
    CALL    LCD_STR
    CALL    LCD_DOSETIME
    MOVLW   ' '
    CALL    LCD_WRITE
    CALL    LCD_LIN2        ; "NOW 07:41  T 24C"
    SETSTR  S_NOW
    CALL    LCD_STR
    MOVF    HOUR,W
    CALL    LCD_2DIG
    MOVLW   ':'
    CALL    LCD_WRITE
    MOVF    MIN,W
    CALL    LCD_2DIG
    SETSTR  S_TEQ
    CALL    LCD_STR
    MOVF    TEMP_C,W
    CALL    LCD_2DIG
    MOVLW   'C'
    GOTO    LCD_WRITE

START_DUE:
    MOVLW   S_DUE
    MOVWF   STATE
    LOG     S_DUEL
    CALL    LOG_DT
    CALL    LOG_END
    CALL    CHIRP
    BSF     F_REDRAW
    RETURN

; ---- DUE: waiting for the user's card ----
ST_DUE:
    CALL    IN_WINDOW
    IORLW   0
    BTFSS   ZERO
    GOTO    SD_DRAW
    MOVF    DAY,W           ; window over: MISSED
    MOVWF   DONE_DAY
    LOG     S_MISSEDL
    CALL    LOG_DT
    CALL    LOG_END
    BSF     F_ALERT
    CALL    ALARM
    SHOW    S_MISSED, S_CARERINF
    MOVLW   S_IDLE
    GOTO    SHOW_MSG
SD_DRAW:
    BTFSS   F_REDRAW
    RETURN
    BCF     F_REDRAW
    SHOW    S_TAPCARD, S_FORPILLS
    RETURN

; ---- user card in the window: one slot, with the IR window open ----
START_DISPENSE:
    BTFSS   F_LIDOPEN       ; interlock: never move with the lid open
    GOTO    SDP_GO
    SHOW    S_CLOSELID, S_BLANK
    MOVLW   S_DUE
    GOTO    SHOW_MSG
SDP_GO:
    MOVF    DAY,W           ; write-ahead: record before moving
    MOVWF   LAST_DAY
    MOVWF   EE_VAL
    MOVLW   E_LASTDAY
    CALL    EE_WRITE
    MOVLW   1
    MOVWF   EE_VAL
    MOVLW   E_BUSY
    CALL    EE_WRITE
    CALL    EE_SUMSAVE
    CLRF    CCP1CON         ; no hum while stepping
    CLRF    T_HUM
    CLRF    IR_COUNT
    CLRF    IR_TICKS
    CLRF    IR_RUN
    BCF     F_IRBLK
    BSF     F_IRWIN         ; set last, after the counters
    BCF     F_MOVED
    MOVLW   SLOT_HI         ; 512 half-steps
    CALL    SET_STEPS
    SHOW    S_DISPENSING, S_PLEASEWAIT
    MOVLW   S_MOVE
    MOVWF   STATE
    RETURN

ST_MOVE:
    BTFSS   F_MOVED
    RETURN
    BCF     F_MOVED
    MOVLW   30              ; watch the beam 3 s more
    MOVWF   T_IR
    MOVLW   S_CHECK
    MOVWF   STATE
    RETURN

ST_CHECK:
    MOVF    T_IR,F
    BTFSS   ZERO
    RETURN
    BCF     F_IRWIN
    MOVF    DAY,W
    MOVWF   DONE_DAY
    INCF    SLOT,F          ; that compartment is used
    MOVF    SLOT,W
    MOVWF   EE_VAL
    MOVLW   E_SLOT
    CALL    EE_WRITE
    CLRF    EE_VAL
    MOVLW   E_BUSY          ; the move is complete
    CALL    EE_WRITE
    CALL    EE_SUMSAVE
    MOVF    IR_COUNT,F
    BTFSS   ZERO
    GOTO    SC_OK
    LOG     S_FAULTEMPTY    ; nothing passed the beam
    CALL    LOG_DT
    CALL    LOG_END
    GOTO    ENTER_FAULT
SC_OK:
    LOG     S_DISPL         ; DISP,MON,0803,3,3
    CALL    LOG_DT
    MOVLW   ','
    CALL    TX_CH
    MOVF    IR_COUNT,W
    CALL    TX_NUM
    MOVLW   ','
    CALL    TX_CH
    MOVF    PILLS,W
    CALL    TX_NUM
    CALL    LOG_END
    SETSTR  S_TAKEPILLS
    CALL    LCD_LINE1
    CALL    LCD_LIN2        ; "COUNTED 3 OF 3  "
    SETSTR  S_COUNTED
    CALL    LCD_STR
    MOVF    IR_COUNT,W
    CALL    LCD_2DIG
    SETSTR  S_OF
    CALL    LCD_STR
    MOVF    PILLS,W
    CALL    LCD_2DIG
    MOVLW   S_IDLE
    GOTO    SHOW_MSG

ENTER_FAULT:
    MOVLW   S_FAULT
    MOVWF   STATE
    BSF     F_ALERT
    CALL    ALARM
    BSF     F_REDRAW
    RETURN

ST_FAULT:                   ; locked until a carer logs in
    BTFSS   F_REDRAW
    RETURN
    BCF     F_REDRAW
    SHOW    S_SEECARER, S_DOSEPROB
    RETURN

ENTER_SETUP:
    MOVLW   S_SETUP
    MOVWF   STATE
    SHOW    S_SETUP1, S_SETUP2
    RETURN

; ---- MSG: hold a message, then go to NEXT_STATE ----
SHOW_MSG:                   ; W = state to return to
    MOVWF   NEXT_STATE
    MOVLW   250             ; 2.5 s
    MOVWF   T_MSG
    MOVLW   S_MSG
    MOVWF   STATE
    RETURN
ST_MSG:
    MOVF    T_MSG,F
    BTFSS   ZERO
    RETURN
    MOVF    NEXT_STATE,W
    MOVWF   STATE
    BSF     F_REDRAW
    RETURN

; =========================================================================
; Big button: short press = next dose, hold = HELP
; =========================================================================
BTN_POLL:
    BTFSS   F_HELP
    GOTO    BP_SHORT
    BCF     F_HELP
    LOG     S_HELPL
    CALL    LOG_DT
    CALL    LOG_END
    BSF     F_ALERT
    CALL    ALARM
    CALL    CAN_SHOW        ; only replace the screen when it is safe
    BTFSC   ZERO
    RETURN
    SHOW    S_HELPSENT, S_CARERINF
    MOVF    STATE,W
    GOTO    SHOW_MSG
BP_SHORT:
    BTFSS   F_SHORT
    RETURN
    BCF     F_SHORT
    CALL    CAN_SHOW
    BTFSC   ZERO
    RETURN
    CALL    LCD_LIN1        ; "NEXT DOSE 08:00 "
    SETSTR  S_NEXTDOSE
    CALL    LCD_STR
    CALL    LCD_DOSETIME
    MOVLW   ' '
    CALL    LCD_WRITE
    SETSTR  S_TODAY         ; TODAY, or TOMORROW once it is done
    MOVF    DAY,W
    XORWF   DONE_DAY,W
    BTFSC   ZERO
    GOTO    BP_TOM
    MOVF    DAY,W
    XORWF   LAST_DAY,W
    BTFSS   ZERO
    GOTO    BP_SHOW
BP_TOM:
    SETSTR  S_TOMORROW
BP_SHOW:
    CALL    LCD_LINE2
    MOVF    STATE,W
    GOTO    SHOW_MSG

CAN_SHOW:                   ; Z = 0 in IDLE, DUE or FAULT (screen may change)
    MOVF    STATE,W         ; (RETLW does not set Z, so set it here)
    XORLW   S_IDLE
    BTFSC   ZERO
    GOTO    CS_YES
    MOVF    STATE,W
    XORLW   S_DUE
    BTFSC   ZERO
    GOTO    CS_YES
    MOVF    STATE,W
    XORLW   S_FAULT
    BTFSC   ZERO
    GOTO    CS_YES
    MOVLW   0
    IORLW   0               ; Z = 1: leave the screen alone
    RETURN
CS_YES:
    MOVLW   1
    IORLW   0               ; Z = 0
    RETURN

; =========================================================================
; Lid switch (debounced 300 ms) and the servo latch
; =========================================================================
LID_POLL:
    BTFSC   LID_SW
    GOTO    LP_RAWOPEN
    BTFSS   F_LIDOPEN       ; closed and known closed
    GOTO    LP_STABLE
    GOTO    LP_CHANGE
LP_RAWOPEN:
    BTFSC   F_LIDOPEN       ; open and known open
    GOTO    LP_STABLE
LP_CHANGE:
    MOVF    T_LIDDB,F       ; the change must last 300 ms
    BTFSS   ZERO
    RETURN
    MOVLW   3
    MOVWF   T_LIDDB
    MOVLW   00001000B       ; toggle F_LIDOPEN (FLAGS3 bit 3)
    XORWF   FLAGS3,F
    BTFSC   F_LIDOPEN
    GOTO    LP_OPENED
    LOG     S_LIDCLOSED
    GOTO    LOG_END
LP_OPENED:
    LOG     S_LIDOPENL
    CALL    LOG_END
    BTFSS   F_LOCKED        ; opened while unlocked: fine
    RETURN
    BTFSC   F_SESSION
    RETURN
    LOG     S_TAMPER        ; opened while locked: forced
    CALL    LOG_DT
    CALL    LOG_END
    BSF     F_ALERT
    CALL    ALARM
    CALL    CAN_SHOW
    BTFSC   ZERO
    RETURN
    SHOW    S_TAMPERA, S_LIDFORCED
    MOVF    STATE,W
    GOTO    SHOW_MSG
LP_STABLE:
    MOVLW   3
    MOVWF   T_LIDDB
    BTFSC   F_SESSION       ; relock: no carer, unlocked, lid closed
    RETURN
    BTFSC   F_LOCKED
    RETURN
    BTFSC   F_LIDOPEN
    RETURN
    GOTO    SERVO_LOCK

SERVO_LOCK:
    BSF     F_LOCKED
    MOVLW   HIGH(SRV_LOCK)
    MOVWF   TMP
    MOVLW   LOW(SRV_LOCK)
    CALL    SERVO_MOVE
    LOG     S_LIDLOCKED
    GOTO    LOG_END

SERVO_UNLOCK:
    MOVF    STEPS_LO,W      ; never while the carousel is moving
    IORWF   STEPS_HI,W
    BTFSS   ZERO
    RETURN
    BCF     F_LOCKED
    MOVLW   HIGH(SRV_UNLOCK)
    MOVWF   TMP
    MOVLW   LOW(SRV_UNLOCK)
    CALL    SERVO_MOVE
    LOG     S_LIDUNLOCKL
    CALL    LOG_DT
    GOTO    LOG_END

SERVO_MOVE:                 ; TMP:W = pulse width in us; 1 s of pulses
    BCF     GIE             ; the ISR reads these three bytes
    BTFSC   GIE
    GOTO    $-2
    MOVWF   SRV_LO
    MOVF    TMP,W
    MOVWF   SRV_HI
    MOVLW   50              ; 50 frames x 20 ms, then the servo rests
    MOVWF   SRV_FRAMES
    BSF     GIE
    RETURN

SET_STEPS:                  ; W = high byte of the half-step count
    MOVWF   TMP
    BCF     GIE
    BTFSC   GIE
    GOTO    $-2
    CLRF    STEPS_LO
    MOVF    TMP,W
    MOVWF   STEPS_HI
    BSF     GIE
    RETURN

; =========================================================================
; Dose window
; =========================================================================
DOSE_DUE:                   ; W = 1 when a dose may start now
    BTFSS   F_CLKOK         ; time unknown: hold every dose
    RETLW   0
    MOVLW   1               ; compartments 1-7 only
    SUBWF   SLOT,W
    SUBLW   6
    BTFSS   CARRY
    RETLW   0
    MOVF    DAY,W           ; at most one dose a day
    XORWF   LAST_DAY,W
    BTFSC   ZERO
    RETLW   0
    MOVF    DAY,W           ; today's window already handled
    XORWF   DONE_DAY,W
    BTFSC   ZERO
    RETLW   0
IN_WINDOW:                  ; W = 1 within WINDOW_MIN after the dose time
    MOVF    DOSE_MLO,W
    SUBWF   MOD_LO,W        ; now - dose, low byte
    MOVWF   AC_LO
    MOVF    DOSE_MHI,W
    BTFSS   CARRY
    INCF    DOSE_MHI,W      ; borrow from the low byte
    SUBWF   MOD_HI,W        ; high byte
    BTFSS   CARRY
    RETLW   0               ; before the dose time
    IORLW   0
    BTFSS   ZERO
    RETLW   0               ; hours later
    MOVLW   WINDOW_MIN
    SUBWF   AC_LO,W         ; C = 1 when the window has passed
    BTFSC   CARRY
    RETLW   0
    RETLW   1

; =========================================================================
; Keypad: scan every 20 ms, report a key once after two equal scans
; =========================================================================
KEY_POLL:
#if SIM_CARDS == 1
    MOVF    SIM_KEY,W       ; simulation: a key typed as Y,k
    BTFSC   ZERO
    GOTO    KP_REAL
    CLRF    SIM_KEY
    GOTO    KEY_EVENT
KP_REAL:
#endif
    CALL    GET_KEY         ; W = ASCII key, 0 = none
    IORLW   0
    BTFSC   ZERO
    RETURN
KEY_EVENT:
    MOVWF   KEY
    MOVF    STATE,W
    XORLW   S_PIN
    BTFSC   ZERO
    GOTO    KE_PIN
    MOVF    STATE,W
    XORLW   S_MENU
    BTFSS   ZERO
    RETURN                  ; keys only matter to the carer
    MOVF    KEY,W
    FCALL    MENU_KEY
    RETURN
KE_PIN:
    MOVF    KEY,W
    FCALL    PIN_KEY
    RETURN

GET_KEY:
    MOVF    T_KEY,F
    BTFSS   ZERO
    RETLW   0
    MOVLW   2
    MOVWF   T_KEY
    CALL    KP_SCAN         ; W = row x 4 + column, or 0xFF
    MOVWF   KP_IDX
    XORWF   KP_PREV,W
    BTFSC   ZERO
    GOTO    GK_SAME
    MOVF    KP_IDX,W        ; changed: start debouncing again
    MOVWF   KP_PREV
    CLRF    KP_DB
    RETLW   0
GK_SAME:
    MOVF    KP_DB,F
    BTFSS   ZERO
    RETLW   0               ; already reported this press
    INCF    KP_DB,F
    MOVF    KP_IDX,W
    XORLW   0xFF
    BTFSC   ZERO
    RETLW   0               ; stable, but no key down
    SETSTR  S_KEYMAP        ; key label from the table in flash
    MOVF    KP_IDX,W
    ADDWF   STRL,F
    BTFSC   CARRY
    INCF    STRH,F
    GOTO    FLASH_RD

; Only the active row is an output (driving 0); idle rows float, so two
; pressed keys can never short two outputs together.
KP_SCAN:
    CLRF    KP_ROW
    MOVLW   00001110B
    MOVWF   KP_MASK
KS_LOOP:
    MOVF    KP_MASK,W
    BANKSEL TRISD
    MOVWF   TRISD
    BANKSEL PORTA
    NOP                     ; let the row settle
    NOP
    NOP
    NOP
    COMF    PORTB,W         ; a pressed column reads 0 -> 1
    ANDLW   00011110B       ; RB1-RB4
    MOVWF   KP_COLS
    BTFSS   ZERO
    GOTO    KS_HIT
    INCF    KP_ROW,F
    BSF     CARRY
    RLF     KP_MASK,F       ; 1110 -> 1101 -> 1011 -> 0111
    MOVLW   0x0F
    ANDWF   KP_MASK,F
    MOVF    KP_ROW,W
    XORLW   4
    BTFSS   ZERO
    GOTO    KS_LOOP
    CALL    KS_IDLE
    RETLW   0xFF
KS_HIT:
    CALL    KS_IDLE
    MOVLW   0
    BTFSC   KP_COLS,1
    GOTO    KS_COL
    MOVLW   1
    BTFSC   KP_COLS,2
    GOTO    KS_COL
    MOVLW   2
    BTFSC   KP_COLS,3
    GOTO    KS_COL
    MOVLW   3
KS_COL:
    MOVWF   KP_COLS         ; column 0-3
    BCF     CARRY
    RLF     KP_ROW,F
    RLF     KP_ROW,W        ; W = row x 4
    ADDWF   KP_COLS,W
    RETURN
KS_IDLE:
    BANKSEL TRISD
    MOVLW   00001111B
    MOVWF   TRISD
    BANKSEL PORTA
    RETURN

; =========================================================================
; RFID cards (polled every 250 ms)
; =========================================================================
CARD_POLL:
    MOVF    T_CARD,F
    BTFSS   ZERO
    RETURN
    MOVLW   25
    MOVWF   T_CARD
#if SIM_CARDS == 1
    BTFSS   F_SIMCARD       ; simulation: K,U or K,C was typed
    RETURN
    BCF     F_SIMCARD
    MOVLW   UID             ; fixed UIDs DE AD BE 01 (U) / 02 (C)
    MOVWF   FSR
    BCF     STATUS,7
    MOVLW   0xDE
    MOVWF   INDF
    INCF    FSR,F
    MOVLW   0xAD
    MOVWF   INDF
    INCF    FSR,F
    MOVLW   0xBE
    MOVWF   INDF
    INCF    FSR,F
    MOVLW   1
    BTFSC   F_SIMC
    MOVLW   2
    MOVWF   INDF
#else
    FCALL    RC_READ_UID    ; W = 1 when a card's UID is in UID[]
    IORLW   0
    BTFSC   ZERO
    RETURN
#endif

CARD_EVENT:
    FCALL    UID_SAME    ; the same card still on the reader?
    BTFSS   ZERO
    GOTO    CE_NEW
    MOVF    T_SAME,F
    BTFSC   ZERO
    GOTO    CE_NEW
    MOVLW   15              ; yes: ignore it until it has gone 1.5 s
    MOVWF   T_SAME
    RETURN
CE_NEW:
    FCALL    UID_KEEP
    MOVLW   15
    MOVWF   T_SAME
    BTFSC   F_LEARN         ; the PC asked to add the next card
    GOTO    CE_LEARN
    MOVF    STATE,W
    XORLW   S_SETUP         ; no carer yet: this card becomes one
    BTFSC   ZERO
    GOTO    CE_FIRST
    FCALL    CARD_FIND    ; W = role: 0 unknown, 1 user, 2 carer
    MOVWF   CARD_ROLE
    XORLW   2
    BTFSC   ZERO
    GOTO    CE_CARER
    MOVF    CARD_ROLE,W
    XORLW   1
    BTFSC   ZERO
    GOTO    CE_USER
    LOG     S_CARDUNK
    CALL    LOG_DT
    CALL    LOG_END
    CALL    CAN_SHOW
    BTFSC   ZERO
    RETURN
    SHOW    S_UNKCARD, S_BLANK
    MOVF    STATE,W
    GOTO    SHOW_MSG

CE_CARER:
    MOVF    STATE,W         ; already in a session: just extend it
    XORLW   S_MENU
    BTFSS   ZERO
    GOTO    CE_C2
    MOVLW   60
    MOVWF   T_SESS
    RETURN
CE_C2:
    CALL    CAN_SHOW
    BTFSC   ZERO
    RETURN
    FCALL    ENTER_PIN
    RETURN

CE_USER:
    MOVF    STATE,W         ; the card is the key to the dose
    XORLW   S_DUE
    BTFSC   ZERO
    GOTO    START_DISPENSE
    MOVF    STATE,W
    XORLW   S_IDLE
    BTFSS   ZERO
    RETURN
    LOG     S_EARLY         ; tapped outside the window
    CALL    LOG_DT
    CALL    LOG_END
    MOVF    DAY,W
    XORWF   LAST_DAY,W
    BTFSC   ZERO
    GOTO    CE_TAKEN
    SHOW    S_NOTYET, S_BLANK
    CALL    LCD_LIN2        ; "NEXT DOSE 08:00 "
    SETSTR  S_NEXTDOSE
    CALL    LCD_STR
    CALL    LCD_DOSETIME
    MOVLW   S_IDLE
    GOTO    SHOW_MSG
CE_TAKEN:
    SHOW    S_TAKEN1, S_TAKEN2
    MOVLW   S_IDLE
    GOTO    SHOW_MSG

CE_FIRST:
    MOVLW   2
    FCALL    CARD_ADD
    LOG     S_CARDCARER
    CALL    LOG_END
    SHOW    S_CARDSAVED, S_PINDEF
    MOVLW   S_IDLE
    GOTO    SHOW_MSG

CE_LEARN:
    BCF     F_LEARN
    MOVLW   1               ; user card, or carer card after LC
    BTFSC   F_LEARNC
    MOVLW   2
    FCALL    CARD_ADD    ; W = 0 when the table is full
    IORLW   0
    BTFSC   ZERO
    GOTO    CL_FULL
    LOG     S_CARDSAVEDL
    MOVLW   'U'
    BTFSC   F_LEARNC
    MOVLW   'C'
    CALL    TX_CH
    CALL    LOG_END
    BSF     F_REDRAW
    RETURN
CL_FULL:
    LOG     S_CARDFULL
    CALL    LOG_END
    BSF     F_REDRAW
    RETURN

; =========================================================================
; PC link: lines from the ring buffer, then commands
;   always:          T,hhmmss,d  set time, d = 1 (Mon) to 7 (Sun)
;                    S           status line
;                    F           fast demo clock on/off (1 s = 1 min)
;   carer session:   D,hhmm      dose time
;                    N,n         pills per dose (1-9)
;                    P,nnnn      new PIN
;                    LU / LC     the next card tapped is a user / carer
;                    X           remove every card
;   simulation only: K,U / K,C   tap the user / carer card
;                    Y,k         press keypad key k
; =========================================================================
RX_POLL:
    MOVF    RX_TAIL,W
    XORWF   RX_HEAD,W
    BTFSC   ZERO
    RETURN                  ; nothing new
    MOVF    RX_TAIL,W       ; take one byte from the ring
    ADDLW   RX_BUF
    MOVWF   FSR
    BCF     STATUS,7
    MOVF    INDF,W
    MOVWF   TMP
    INCF    RX_TAIL,W
    ANDLW   0x0F
    MOVWF   RX_TAIL
    MOVF    TMP,W           ; CR or LF ends the line
    XORLW   0x0D
    BTFSC   ZERO
    GOTO    RX_LINE
    MOVF    TMP,W
    XORLW   0x0A
    BTFSC   ZERO
    GOTO    RX_LINE
    MOVLW   'a'             ; lower case -> upper case
    SUBWF   TMP,W
    SUBLW   'z' - 'a'
    MOVLW   0x20
    BTFSC   CARRY
    SUBWF   TMP,F
    MOVLW   LINE_MAX        ; keep at most 20 characters
    XORWF   LINE_LEN,W
    BTFSC   ZERO
    RETURN
    MOVF    LINE_LEN,W
    ADDLW   RXLINE
    MOVWF   FSR
    MOVF    TMP,W
    MOVWF   INDF
    INCF    LINE_LEN,F
    RETURN
RX_LINE:
    MOVF    LINE_LEN,F
    BTFSC   ZERO
    RETURN                  ; empty line (the LF after a CR)
    FCALL    DO_CMD
    CLRF    LINE_LEN
    RETURN

; =========================================================================
; Log lines: text, then *hh (XOR of every character before the *)
; =========================================================================
LOG_START:
    CLRF    CSUM
    RETURN

TX_CH:                      ; send W and add it to the checksum
    XORWF   CSUM,F
TX_RAW:                     ; send W (not in the checksum)
    BTFSS   TXIF            ; wait for a free TXREG
    GOTO    $-1
    MOVWF   TXREG
    RETURN

TX_STR:                     ; send the string at STRH:STRL
    CALL    FLASH_RD
    IORLW   0
    BTFSC   ZERO
    RETURN
    CALL    TX_CH
    GOTO    TX_STR

TX_NUM:                     ; W (0-255) in decimal, no leading zeros
    CALL    BIN2DEC
    MOVF    D_HUND,W
    BTFSC   ZERO
    GOTO    TN_TENS
    ADDLW   '0'
    CALL    TX_CH
    MOVF    D_TENS,W
    GOTO    TN_TENS_OUT
TN_TENS:
    MOVF    D_TENS,W
    BTFSC   ZERO
    GOTO    TN_ONES
TN_TENS_OUT:
    ADDLW   '0'
    CALL    TX_CH
TN_ONES:
    MOVF    D_ONES,W
    ADDLW   '0'
    GOTO    TX_CH

TX_2DIG:                    ; W (0-99) as two digits. No CALLs in here:
    MOVWF   D_ONES          ; every timestamped log line passes through,
    CLRF    D_TENS          ; so this keeps the hardware stack shallow
T2_TENS:
    MOVLW   10
    SUBWF   D_ONES,W
    BTFSS   CARRY
    GOTO    T2_SEND
    MOVWF   D_ONES
    INCF    D_TENS,F
    GOTO    T2_TENS
T2_SEND:
    MOVF    D_TENS,W        ; first digit: TX_CH written out in line
    ADDLW   '0'
    XORWF   CSUM,F
    BTFSS   TXIF
    GOTO    $-1
    MOVWF   TXREG
    MOVF    D_ONES,W        ; second digit
    ADDLW   '0'
    GOTO    TX_CH

TX_HEX:                     ; W as two hex digits (not in the checksum)
    MOVWF   TMP
    SWAPF   TMP,W
    CALL    HEXDIG
    CALL    TX_RAW
    MOVF    TMP,W
    CALL    HEXDIG
    GOTO    TX_RAW
HEXDIG:                     ; low nibble of W -> '0'-'9', 'A'-'F'
    ANDLW   0x0F
    MOVWF   NUM_TMP
    MOVLW   10
    SUBWF   NUM_TMP,W       ; C = 1 when 10 or more
    MOVF    NUM_TMP,W
    BTFSC   CARRY
    ADDLW   7
    ADDLW   '0'
    RETURN

LOG_DT:                     ; ",MON,0741"
    MOVLW   ','
    CALL    TX_CH
    SETSTR  S_DAYS          ; "MONTUEWEDTHUFRISATSUN"
    MOVF    DAY,W           ; offset = DAY x 3
    ADDWF   DAY,W
    ADDWF   DAY,W
    ADDWF   STRL,F
    BTFSC   CARRY
    INCF    STRH,F
    MOVLW   3
    MOVWF   CNT
LD_DAY:
    CALL    FLASH_RD
    CALL    TX_CH
    DECFSZ  CNT,F
    GOTO    LD_DAY
    MOVLW   ','
    CALL    TX_CH
    MOVF    HOUR,W
    CALL    TX_2DIG
    MOVF    MIN,W
    GOTO    TX_2DIG

LOG_END:                    ; *hh, CR, LF
    MOVLW   '*'
    CALL    TX_RAW
    MOVF    CSUM,W
    CALL    TX_HEX
    MOVLW   0x0D
    CALL    TX_RAW
    MOVLW   0x0A
    GOTO    TX_RAW

LOG_RESET:                  ; RESET,<cause> then READY
    LOG     S_RESETL
    SETSTR  S_RMCLR
    MOVF    ISR_TMP,W
    XORLW   1
    BTFSC   ZERO
    GOTO    LR_POR
    MOVF    ISR_TMP,W
    XORLW   2
    BTFSC   ZERO
    GOTO    LR_BOR
    MOVF    ISR_TMP,W
    XORLW   3
    BTFSS   ZERO
    GOTO    LR_SEND
    SETSTR  S_RWDT
    GOTO    LR_SEND
LR_POR:
    SETSTR  S_RPOR
    GOTO    LR_SEND
LR_BOR:
    SETSTR  S_RBOR
LR_SEND:
    CALL    TX_STR
    CALL    LOG_END
    LOG     S_READY
    GOTO    LOG_END

; =========================================================================
; LCD (HD44780, 4-bit). Same routine names as course Activity 15.
; Wiring: RS = RE0, E = RE1, D4-D7 = RD4-RD7. A nibble is written to
; PORTD in one go with RD0-RD3 = 0, so the keypad row latches stay 0.
; =========================================================================
LCD_BEGIN:
    BCF     LCD_E
    BCF     LCD_RS
    CALL    DELAY_20MS      ; wait 20 ms after power-up
    MOVLW   00110000B       ; 0x3 three times
    CALL    LCD_4H
    CALL    FETCH_CMD
    CALL    DELAY_4500US
    MOVLW   00110000B
    CALL    LCD_4H
    CALL    FETCH_CMD
    CALL    DELAY_150US
    MOVLW   00110000B
    CALL    LCD_4H
    CALL    FETCH_CMD
    CALL    DELAY_150US
    MOVLW   00100000B       ; 0x2: 4-bit interface
    CALL    LCD_4H
    CALL    FETCH_CMD
    CALL    DELAY_150US
    MOVLW   00101000B       ; 2 lines, 4-bit, 5x8
    CALL    LCD_CMD
    MOVLW   00001000B       ; display off
    CALL    LCD_CMD
    CALL    LCD_CLEAR
    MOVLW   00001100B       ; display on, no cursor
    CALL    LCD_CMD
    MOVLW   00000110B       ; auto increment
    GOTO    LCD_CMD

LCD_4H:                     ; W bits 7-4 -> D7-D4
    ANDLW   0xF0
    MOVWF   PORTD
    RETURN

; LCD_CMD and LCD_WRITE do the nibble write and the E pulse in line
; (no calls), which keeps the deepest call chain short: the PIC16 has
; only 8 levels of hardware stack, and the interrupt needs one of them.
LCD_CMD:
    MOVWF   LCD_TEMP
    BCF     LCD_RS          ; RS = 0: instruction
    GOTO    LCD_BYTE
LCD_WRITE:
    MOVWF   LCD_TEMP
    BSF     LCD_RS          ; RS = 1: data
LCD_BYTE:
    MOVF    LCD_TEMP,W      ; high nibble on D7-D4, RD0-RD3 = 0
    ANDLW   0xF0
    MOVWF   PORTD
    BSF     LCD_E
    NOP
    NOP
    BCF     LCD_E
    SWAPF   LCD_TEMP,W      ; low nibble
    ANDLW   0xF0
    MOVWF   PORTD
    BSF     LCD_E
    NOP
    NOP
    BCF     LCD_E
    BTFSS   LCD_RS          ; instruction: 2 ms (clear and home need
    GOTO    DELAY_2000US    ; 1.6 ms); character: about 40 us
    GOTO    DELAY_50US

FETCH_CMD:
    BCF     LCD_RS          ; RS = 0: instruction
    BSF     LCD_E
    NOP
    NOP
    BCF     LCD_E
    RETURN
FETCH_DATA:
    BSF     LCD_RS          ; RS = 1: data
    BSF     LCD_E
    NOP
    NOP
    BCF     LCD_E
    RETURN

LCD_CLEAR:
    MOVLW   00000001B
    GOTO    LCD_CMD
LCD_LIN1:
    MOVLW   10000000B       ; DDRAM address 0x00
    GOTO    LCD_CMD
LCD_LIN2:
    MOVLW   11000000B       ; DDRAM address 0x40
    GOTO    LCD_CMD

LCD_LINE1:                  ; string at STRH:STRL on line 1, padded
    CALL    LCD_LIN1
    GOTO    LCD_PAD16
LCD_LINE2:
    CALL    LCD_LIN2
LCD_PAD16:                  ; print the string, then spaces up to 16
    MOVLW   16
    MOVWF   CNT
LPD_CHR:
    CALL    FLASH_RD
    IORLW   0
    BTFSC   ZERO
    GOTO    LPD_SPACE
    CALL    LCD_WRITE
    DECFSZ  CNT,F
    GOTO    LPD_CHR
    RETURN
LPD_SPACE:
    MOVLW   ' '
    CALL    LCD_WRITE
    DECFSZ  CNT,F
    GOTO    LPD_SPACE
    RETURN

LCD_STR:                    ; string at STRH:STRL, no padding
    CALL    FLASH_RD
    IORLW   0
    BTFSC   ZERO
    RETURN
    CALL    LCD_WRITE
    GOTO    LCD_STR

LCD_2DIG:                   ; W as two digits (99 at most)
    MOVWF   TMP
    MOVLW   100
    SUBWF   TMP,W           ; C = 1 when 100 or more
    MOVF    TMP,W
    BTFSC   CARRY
    MOVLW   99
    CALL    BIN2DEC
    MOVF    D_TENS,W
    ADDLW   '0'
    CALL    LCD_WRITE
    MOVF    D_ONES,W
    ADDLW   '0'
    GOTO    LCD_WRITE

LCD_DOSETIME:               ; "08:00"
    MOVF    DOSE_H,W
    CALL    LCD_2DIG
    MOVLW   ':'
    CALL    LCD_WRITE
    MOVF    DOSE_M,W
    GOTO    LCD_2DIG

; =========================================================================
; Read one character of text from program memory
; =========================================================================
; Each character is a RETLW instruction, so reading one means jumping to
; it: FR_JUMP loads the 13-bit address STRH:STRL into PCLATH and PCL, and
; the RETLW there returns straight to FLASH_RD with the character in W.
; The jump leaves PCLATH pointing at the text page, so FLASH_RD clears it
; (this routine is in page 0) before the caller's next CALL or GOTO.
FLASH_RD:                   ; W = character at STRH:STRL, then the pointer moves on
    CALL    FR_JUMP
    CLRF    PCLATH          ; back to page 0 (W is kept)
    INCF    STRL,F
    BTFSC   ZERO
    INCF    STRH,F
    RETURN
FR_JUMP:
    MOVF    STRH,W
    MOVWF   PCLATH          ; PCLATH = high bits of the address
    MOVF    STRL,W
    MOVWF   PCL             ; jump: the RETLW there returns to FLASH_RD

; =========================================================================
; Data EEPROM
; =========================================================================
EE_READ:                    ; W = address -> W = data
    BANKSEL EEADR
    MOVWF   EEADR
    BANKSEL EECON1
    BCF     EEPGD           ; data memory
    BSF     RD
    BANKSEL EEDATA
    MOVF    EEDATA,W
    BANKSEL PORTA
    RETURN

EE_WRITE:                   ; W = address, EE_VAL = data (about 5 ms)
    BANKSEL EEADR
    MOVWF   EEADR
    MOVF    EE_VAL,W
    MOVWF   EEDATA
    BANKSEL EECON1
    BCF     EEPGD
    BSF     WREN
    MOVF    INTCON,W        ; remember whether interrupts were on
    MOVWF   EE_ADR
    BCF     GIE             ; the unlock sequence needs them off
    BTFSC   GIE
    GOTO    $-2
    MOVLW   0x55
    MOVWF   EECON2
    MOVLW   0xAA
    MOVWF   EECON2
    BSF     WR
    BTFSC   EE_ADR,7
    BSF     GIE
    BCF     WREN
EW_WAIT:
    CLRWDT
    BTFSC   WR
    GOTO    EW_WAIT
    BANKSEL PORTA
    RETURN

EE_SUM:                     ; W = 8-bit sum of EEPROM 0x00-0x0E
    CLRF    TMP
    CLRF    TMP2
ES_LOOP:
    MOVF    TMP2,W
    CALL    EE_READ
    ADDWF   TMP,F
    INCF    TMP2,F
    MOVLW   0x0F
    XORWF   TMP2,W
    BTFSS   ZERO
    GOTO    ES_LOOP
    MOVF    TMP,W
    RETURN

EE_SUMSAVE:
    CALL    EE_SUM
    MOVWF   EE_VAL
    MOVLW   E_SUM
    GOTO    EE_WRITE

; =========================================================================
; Arithmetic helpers
; =========================================================================
DOSE_TO_M:                  ; DOSE_MHI:DOSE_MLO = DOSE_H x 60 + DOSE_M
    MOVF    DOSE_H,W
    MOVWF   NUM_TMP
    MOVF    DOSE_M,W
    MOVWF   TMP
    CALL    HM_TO_M
    MOVF    AC_LO,W
    MOVWF   DOSE_MLO
    MOVF    AC_HI,W
    MOVWF   DOSE_MHI
    RETURN

HM_TO_M:                    ; AC = NUM_TMP (hours) x 60 + TMP (minutes)
    CLRF    AC_HI           ; 60h = 64h - 4h
    MOVF    NUM_TMP,W
    MOVWF   AC_LO
    MOVLW   6
    MOVWF   CNT
HM_X64:
    BCF     CARRY
    RLF     AC_LO,F
    RLF     AC_HI,F
    DECFSZ  CNT,F
    GOTO    HM_X64
    CLRF    BC_HI           ; BC = 4h
    MOVF    NUM_TMP,W
    MOVWF   BC_LO
    BCF     CARRY
    RLF     BC_LO,F
    RLF     BC_HI,F
    BCF     CARRY
    RLF     BC_LO,F
    RLF     BC_HI,F
    MOVF    BC_LO,W         ; AC = AC - BC
    SUBWF   AC_LO,F
    BTFSS   CARRY
    DECF    AC_HI,F
    MOVF    BC_HI,W
    SUBWF   AC_HI,F
    MOVF    TMP,W           ; + minutes
    ADDWF   AC_LO,F
    BTFSC   CARRY
    INCF    AC_HI,F
    RETURN

BIN2DEC:                    ; W (0-255) -> D_HUND, D_TENS, D_ONES
    MOVWF   D_ONES
    CLRF    D_HUND
    CLRF    D_TENS
BD_HUND:
    MOVLW   100
    SUBWF   D_ONES,W
    BTFSS   CARRY
    GOTO    BD_TENS
    MOVWF   D_ONES
    INCF    D_HUND,F
    GOTO    BD_HUND
BD_TENS:
    MOVLW   10
    SUBWF   D_ONES,W
    BTFSS   CARRY
    RETURN
    MOVWF   D_ONES
    INCF    D_TENS,F
    GOTO    BD_TENS

; =========================================================================
; LM35 on AN0: average of 16 readings, then T = (ADC x 125 + 128) / 256
; (5 V / 1024 per step and 10 mV per degree C: 0.488 C per step)
; =========================================================================
READ_TEMP:
    CLRF    AC_LO
    CLRF    AC_HI
    MOVLW   16
    MOVWF   CNT
RT_LOOP:
    BSF     GO              ; start a conversion
    BTFSC   GO
    GOTO    $-1
    BANKSEL ADRESL          ; bank 1
    MOVF    ADRESL,W
    BANKSEL PORTA
    ADDWF   AC_LO,F
    BTFSC   CARRY
    INCF    AC_HI,F
    MOVF    ADRESH,W
    ADDWF   AC_HI,F
    DECFSZ  CNT,F
    GOTO    RT_LOOP
    MOVLW   4               ; sum / 16
    MOVWF   CNT
RT_DIV:
    BCF     CARRY
    RRF     AC_HI,F
    RRF     AC_LO,F
    DECFSZ  CNT,F
    GOTO    RT_DIV
    MOVF    AC_LO,W
    MOVWF   AD_LO
    MOVF    AC_HI,W
    MOVWF   AD_HI
    MOVLW   0xFE            ; above 2.5 V is not an LM35 reading
    ANDWF   AD_HI,W
    BTFSC   ZERO
    GOTO    RT_CALC
    MOVLW   249
    MOVWF   TEMP_C
    RETURN
RT_CALC:                    ; ADC x 125 = ADC x 128 - ADC x 2 - ADC
    MOVLW   7
    MOVWF   CNT
RT_X128:
    BCF     CARRY
    RLF     AC_LO,F
    RLF     AC_HI,F
    DECFSZ  CNT,F
    GOTO    RT_X128
    BCF     CARRY           ; BC = ADC x 2
    RLF     AD_LO,W
    MOVWF   BC_LO
    RLF     AD_HI,W
    MOVWF   BC_HI
    MOVF    BC_LO,W         ; AC = AC - BC
    SUBWF   AC_LO,F
    BTFSS   CARRY
    DECF    AC_HI,F
    MOVF    BC_HI,W
    SUBWF   AC_HI,F
    MOVF    AD_LO,W         ; AC = AC - ADC
    SUBWF   AC_LO,F
    BTFSS   CARRY
    DECF    AC_HI,F
    MOVF    AD_HI,W
    SUBWF   AC_HI,F
    MOVLW   0x80            ; round, then / 256
    ADDWF   AC_LO,F
    BTFSC   CARRY
    INCF    AC_HI,F
    MOVF    AC_HI,W
    MOVWF   TEMP_C
    RETURN

TEMP_CHECK:                 ; HEAT and COLD alerts with 1 C of hysteresis
    BTFSC   F_HEAT
    GOTO    TC_HOT
    MOVLW   HEAT_C
    SUBWF   TEMP_C,W        ; C = 1 at HEAT_C or above
    BTFSS   CARRY
    GOTO    TC_COLD
    BSF     F_HEAT
    BSF     F_ALERT
    LOG     S_HEAT
    MOVF    TEMP_C,W
    CALL    TX_NUM
    MOVLW   'C'
    CALL    TX_CH
    CALL    LOG_END
    GOTO    TC_COLD
TC_HOT:
    MOVLW   HEAT_C - 1
    SUBWF   TEMP_C,W        ; C = 0 below HEAT_C - 1: clear
    BTFSS   CARRY
    BCF     F_HEAT
TC_COLD:
    BTFSC   F_COLD
    GOTO    TC_COLDON
    MOVLW   COLD_C + 1
    SUBWF   TEMP_C,W        ; C = 0 at COLD_C or below
    BTFSC   CARRY
    RETURN
    BSF     F_COLD
    BSF     F_ALERT
    LOG     S_COLD
    MOVF    TEMP_C,W
    CALL    TX_NUM
    MOVLW   'C'
    CALL    TX_CH
    GOTO    LOG_END
TC_COLDON:
    MOVLW   COLD_C + 2
    SUBWF   TEMP_C,W        ; C = 1 above COLD_C + 1: clear
    BTFSC   CARRY
    BCF     F_COLD
    RETURN

; =========================================================================
; Delays at 4 MHz (1 us per instruction), from the course codes
; =========================================================================
DELAY_20MS:
    MOVLW   0XF7
    MOVWF   A1
    MOVLW   0X1A
    MOVWF   A2
    DECFSZ  A1,F
    GOTO    $-1
    DECFSZ  A2,F
    GOTO    $-3
    RETURN
DELAY_4500US:
    MOVLW   0XD5
    MOVWF   A1
    MOVLW   0X06
    MOVWF   A2
    DECFSZ  A1,F
    GOTO    $-1
    DECFSZ  A2,F
    GOTO    $-3
    RETURN
DELAY_2000US:
    MOVLW   0X96
    MOVWF   A1
    MOVLW   0X03
    MOVWF   A2
    DECFSZ  A1,F
    GOTO    $-1
    DECFSZ  A2,F
    GOTO    $-3
    RETURN
DELAY_150US:
    MOVLW   0X30
    MOVWF   A1
    DECFSZ  A1,F
    GOTO    $-1
    NOP
    RETURN
DELAY_50US:
    MOVLW   0X0F
    MOVWF   A1
    DECFSZ  A1,F
    GOTO    $-1
    RETURN



; cross-page stubs (a skip instruction skips one word only)
XP0_1:
    FCALL   ST_PIN
    RETURN
XP0_2:
    FCALL   ST_MENU
    RETURN
XP0_3:
    FCALL   ST_HOME
    RETURN

; =========================================================================
; Program-memory page 1 (0x0800-0x0FFF): carer, PC commands, EEPROM
; load. Inside this page, CALL/GOTO operands are masked with 0x7FF;
; calls to page 0 use FCALL. Page 0 enters these routines with FCALL.
; =========================================================================
    ORG     0x0800
; =========================================================================
; Carer: card, then PIN, then the menu
; =========================================================================
ENTER_PIN:                  ; called with a carer card
    MOVF    T_LOCK_LO,W
    IORWF   T_LOCK_HI,W
    BTFSC   ZERO
    GOTO    EP_GO & 0x7FF
    FSHOW    S_LOCKEDOUT, S_TRYLATER
    MOVF    STATE,W
    CALLP0    SHOW_MSG
    RETURN
EP_GO:
    MOVF    STATE,W         ; where to go back to without a session
    MOVWF   NEXT_STATE
    CLRF    PIN_POS
    MOVLW   30              ; 30 s to type the PIN
    MOVWF   T_SESS
    MOVLW   S_PIN
    MOVWF   STATE
    FSHOW    S_ENTERPIN, S_BLANK
    RETURN

ST_PIN:
    MOVF    T_SESS,F
    BTFSS   ZERO
    RETURN
    MOVF    NEXT_STATE,W    ; no PIN in time: back where we were
    MOVWF   STATE
    BSF     F_REDRAW
    RETURN

PIN_KEY:                    ; W = key while the PIN is asked for
    MOVWF   KEY
    MOVLW   30
    MOVWF   T_SESS
    MOVF    KEY,W
    XORLW   '*'             ; * clears
    BTFSC   ZERO
    GOTO    EP_GO_CLEAR & 0x7FF
    MOVF    KEY,W
    XORLW   '#'             ; # checks
    BTFSC   ZERO
    GOTO    PIN_CHECK & 0x7FF
    MOVLW   '0'             ; only digits from here on
    SUBWF   KEY,W
    SUBLW   9
    BTFSS   CARRY
    RETURN
    MOVLW   4
    XORWF   PIN_POS,W
    BTFSC   ZERO
    RETURN                  ; already 4 digits
    MOVF    PIN_POS,W       ; PIN_BUF[pos] = key
    ADDLW   PIN_BUF
    MOVWF   FSR
    BCF     STATUS,7
    MOVF    KEY,W
    MOVWF   INDF
    MOVF    PIN_POS,W       ; cursor: line 2, column 6 + position
    ADDLW   0xC6
    CALLP0    LCD_CMD
    INCF    PIN_POS,F
    MOVLW   '*'             ; show a star, never the digit
    CALLP0    LCD_WRITE
    RETURN
EP_GO_CLEAR:
    CLRF    PIN_POS
    FSHOW    S_ENTERPIN, S_BLANK
    RETURN

PIN_CHECK:
    MOVLW   4
    XORWF   PIN_POS,W
    BTFSS   ZERO
    RETURN                  ; not 4 digits yet
    CLRF    CNT
PC_LOOP:
    MOVF    CNT,W           ; EEPROM digit
    ADDLW   E_PIN
    CALLP0    EE_READ
    MOVWF   TMP
    MOVF    CNT,W           ; typed digit
    ADDLW   PIN_BUF
    MOVWF   FSR
    BCF     STATUS,7
    MOVF    INDF,W
    XORWF   TMP,W
    BTFSS   ZERO
    GOTO    PIN_BAD & 0x7FF
    INCF    CNT,F
    MOVLW   4
    XORWF   CNT,W
    BTFSS   ZERO
    GOTO    PC_LOOP & 0x7FF
    CLRF    PIN_FAILS       ; right PIN
    MOVF    LOCK_LEVEL,F
    BTFSC   ZERO
    GOTO    START_SESSION & 0x7FF
    CLRF    LOCK_LEVEL
    CLRF    EE_VAL
    MOVLW   E_LOCKLVL
    CALLP0    EE_WRITE
    CALLP0    EE_SUMSAVE
    GOTO    START_SESSION & 0x7FF

PIN_BAD:
    CLRF    PIN_POS
    INCF    PIN_FAILS,F
    FLOG     S_PINFAIL    ; PINFAIL,MON,1422,1
    CALLP0    LOG_DT
    MOVLW   ','
    CALLP0    TX_CH
    MOVF    PIN_FAILS,W
    CALLP0    TX_NUM
    CALLP0    LOG_END
    MOVLW   3
    SUBWF   PIN_FAILS,W
    BTFSC   CARRY
    GOTO    PIN_LOCKOUT & 0x7FF
    FSHOW    S_WRONGPIN, S_BLANK
    RETURN

PIN_LOCKOUT:                ; 60 s x 2^level, level 0-4 (1 to 16 min)
    CLRF    PIN_FAILS
    MOVLW   60
    MOVWF   T_LOCK_LO
    CLRF    T_LOCK_HI
    MOVF    LOCK_LEVEL,W
    MOVWF   CNT
    BTFSC   ZERO
    GOTO    PL_SET & 0x7FF
PL_SHIFT:
    BCF     CARRY
    RLF     T_LOCK_LO,F
    RLF     T_LOCK_HI,F
    DECFSZ  CNT,F
    GOTO    PL_SHIFT & 0x7FF
PL_SET:
    MOVLW   4
    XORWF   LOCK_LEVEL,W
    BTFSS   ZERO
    INCF    LOCK_LEVEL,F    ; next lockout is twice as long
    MOVF    LOCK_LEVEL,W    ; saved, so a reset does not clear it
    MOVWF   EE_VAL
    MOVLW   E_LOCKLVL
    CALLP0    EE_WRITE
    CALLP0    EE_SUMSAVE
    FLOG     S_LOCKOUTL
    CALLP0    LOG_DT
    CALLP0    LOG_END
    CALLP0    ALARM
    FSHOW    S_LOCKEDOUT, S_TRYLATER
    MOVF    NEXT_STATE,W
    CALLP0    SHOW_MSG
    RETURN

START_SESSION:
    BSF     F_SESSION
    BCF     F_ALERT         ; the carer has seen the alerts
    MOVLW   60
    MOVWF   T_SESS
    FLOG     S_CARERIN
    CALLP0    LOG_DT
    CALLP0    LOG_END
    MOVLW   S_MENU
    MOVWF   STATE
    BSF     F_REDRAW
    RETURN

ST_MENU:
    MOVF    T_SESS,F        ; 60 s without a key ends the session
    BTFSC   ZERO
    GOTO    END_SESSION & 0x7FF
    BTFSS   F_REDRAW
    RETURN
    BCF     F_REDRAW
    BTFSS   F_LEARN
    GOTO    SM_LOCK & 0x7FF
    FSHOW    S_TAPNEW, S_BLANK
    RETURN
SM_LOCK:
    BTFSS   F_LOCKED
    GOTO    SM_OPEN & 0x7FF
    FSHOW    S_MENU1, S_MENU2
    RETURN
SM_OPEN:
    FSHOW    S_LIDUNLOCKED, S_MENU2
    RETURN

MENU_KEY:                   ; W = key in the carer menu
    MOVWF   KEY
    MOVLW   60
    MOVWF   T_SESS
    BSF     F_REDRAW
    MOVF    KEY,W
    XORLW   '1'
    BTFSC   ZERO
    GOTO    XP1_4 & 0x7FF    ; 1 = open the lid
    MOVF    KEY,W
    XORLW   'D'
    BTFSC   ZERO
    GOTO    END_SESSION & 0x7FF    ; D = done
    MOVF    KEY,W
    XORLW   '2'
    BTFSS   ZERO
    RETURN
    BTFSS   F_LIDOPEN       ; 2 = refill: home with the lid closed
    GOTO    MK_HOME & 0x7FF
    FSHOW    S_CLOSELID, S_THEN2
    MOVLW   S_MENU
    CALLP0    SHOW_MSG
    RETURN
MK_HOME:
    BCF     F_HOMEOK
    BCF     F_MOVED
    BSF     F_HOMING
    CLRF    CCP1CON
    MOVLW   HOME_HI         ; at most one full turn
    CALLP0    SET_STEPS
    FSHOW    S_HOMING, S_PLEASEWAIT
    MOVLW   S_HOME
    MOVWF   STATE
    RETURN

ST_HOME:
    BTFSS   F_MOVED
    RETURN
    BCF     F_MOVED
    MOVLW   60
    MOVWF   T_SESS
    BTFSS   F_HOMEOK
    GOTO    SH_ERR & 0x7FF
    MOVLW   1               ; blank over the hole: compartment 1 is next
    MOVWF   SLOT
    MOVWF   EE_VAL
    MOVLW   E_SLOT
    CALLP0    EE_WRITE
    CLRF    EE_VAL
    MOVLW   E_BUSY
    CALLP0    EE_WRITE
    CALLP0    EE_SUMSAVE
    FLOG     S_REFILLOK
    CALLP0    LOG_END
    FSHOW    S_REFILLED, S_NEXTSLOT1
    MOVLW   S_MENU
    CALLP0    SHOW_MSG
    RETURN
SH_ERR:
    FLOG     S_HOMEFAIL
    CALLP0    LOG_END
    FSHOW    S_HOMEERR, S_CHECKSENS
    MOVLW   S_MENU
    CALLP0    SHOW_MSG
    RETURN

END_SESSION:
    BCF     F_SESSION
    BCF     F_LEARN
    FLOG     S_CAREROUT
    CALLP0    LOG_DT
    CALLP0    LOG_END
    MOVLW   S_IDLE          ; the lid locks itself once it is closed
    MOVWF   STATE
    BSF     F_REDRAW
    CALL    HAS_CARER & 0x7FF    ; all carer cards removed: setup again
    BTFSC   ZERO
    GOTO    XP1_5 & 0x7FF
    RETURN


LINE_AT:                    ; W = index -> W = RXLINE[index]
    ADDLW   RXLINE
    MOVWF   FSR
    BCF     STATUS,7
    MOVF    INDF,W
    RETURN

GET2:                       ; W = index of two digits in RXLINE -> W = 0-99
    MOVWF   CNT
    CALL    LINE_AT & 0x7FF
    ADDLW   -'0'            ; tens digit
    MOVWF   TMP
    BCF     CARRY
    RLF     TMP,F           ; 2t
    MOVF    TMP,W
    BCF     CARRY
    RLF     TMP,F           ; 4t
    RLF     TMP,F           ; 8t
    ADDWF   TMP,F           ; 10t
    INCF    CNT,W
    CALL    LINE_AT & 0x7FF
    ADDLW   -'0'            ; ones digit
    ADDWF   TMP,W
    RETURN

DO_CMD:
    MOVLW   0
    CALL    LINE_AT & 0x7FF
    MOVWF   KEY
    XORLW   'T'
    BTFSC   ZERO
    GOTO    CMD_T & 0x7FF
    MOVF    KEY,W
    XORLW   'S'
    BTFSC   ZERO
    GOTO    CMD_S & 0x7FF
    MOVF    KEY,W
    XORLW   'F'
    BTFSC   ZERO
    GOTO    CMD_F & 0x7FF
#if SIM_CARDS == 1
    MOVF    KEY,W
    XORLW   'K'
    BTFSC   ZERO
    GOTO    CMD_K & 0x7FF
    MOVF    KEY,W
    XORLW   'Y'
    BTFSC   ZERO
    GOTO    CMD_Y & 0x7FF
#endif
    MOVF    KEY,W           ; from here on: carer session only
    XORLW   'D'
    BTFSC   ZERO
    GOTO    CMD_D & 0x7FF
    MOVF    KEY,W
    XORLW   'N'
    BTFSC   ZERO
    GOTO    CMD_N & 0x7FF
    MOVF    KEY,W
    XORLW   'P'
    BTFSC   ZERO
    GOTO    CMD_P & 0x7FF
    MOVF    KEY,W
    XORLW   'L'
    BTFSC   ZERO
    GOTO    CMD_L & 0x7FF
    MOVF    KEY,W
    XORLW   'X'
    BTFSC   ZERO
    GOTO    CMD_X & 0x7FF
CMD_ERR:
    FLOG     S_ERR
    CALLP0    LOG_END
    RETURN
CMD_DENIED:
    FLOG     S_DENIED
    CALLP0    LOG_END
    RETURN
CMD_OK:
    FLOG     S_OK
    CALLP0    LOG_END
    RETURN

CMD_T:                      ; T,hhmmss,d
    MOVLW   10
    XORWF   LINE_LEN,W
    BTFSS   ZERO
    GOTO    CMD_ERR & 0x7FF
    MOVLW   2
    CALL    GET2 & 0x7FF
    MOVWF   D_HUND          ; hours
    MOVLW   24
    SUBWF   D_HUND,W
    BTFSC   CARRY
    GOTO    CMD_ERR & 0x7FF
    MOVLW   4
    CALL    GET2 & 0x7FF
    MOVWF   D_TENS          ; minutes
    MOVLW   60
    SUBWF   D_TENS,W
    BTFSC   CARRY
    GOTO    CMD_ERR & 0x7FF
    MOVLW   6
    CALL    GET2 & 0x7FF
    MOVWF   D_ONES          ; seconds
    MOVLW   60
    SUBWF   D_ONES,W
    BTFSC   CARRY
    GOTO    CMD_ERR & 0x7FF
    MOVLW   9
    CALL    LINE_AT & 0x7FF
    ADDLW   -'1'            ; day 0-6
    MOVWF   NUM_TMP
    MOVLW   7
    SUBWF   NUM_TMP,W
    BTFSC   CARRY
    GOTO    CMD_ERR & 0x7FF
    MOVF    NUM_TMP,W
    MOVWF   DAY
    MOVF    D_ONES,W
    MOVWF   SEC
    MOVF    D_TENS,W
    MOVWF   MIN
    MOVWF   TMP
    MOVF    D_HUND,W
    MOVWF   HOUR
    MOVWF   NUM_TMP
    CALLP0    HM_TO_M    ; minute of the day
    MOVF    AC_LO,W
    MOVWF   MOD_LO
    MOVF    AC_HI,W
    MOVWF   MOD_HI
    BSF     F_CLKOK
    BSF     F_REDRAW
    FLOG     S_TIMEL
    CALLP0    LOG_DT
    CALLP0    LOG_END
    RETURN

CMD_S:                      ; STATUS,MON,0741,<slot>,<dose>,<pills>,<temp>C,<lid>
    FLOG     S_STATUSL
    CALLP0    LOG_DT
    MOVLW   ','
    CALLP0    TX_CH
    MOVF    SLOT,W
    CALLP0    TX_NUM
    MOVLW   ','
    CALLP0    TX_CH
    MOVF    DOSE_H,W
    CALLP0    TX_2DIG
    MOVF    DOSE_M,W
    CALLP0    TX_2DIG
    MOVLW   ','
    CALLP0    TX_CH
    MOVF    PILLS,W
    CALLP0    TX_NUM
    MOVLW   ','
    CALLP0    TX_CH
    MOVF    TEMP_C,W
    CALLP0    TX_NUM
    MOVLW   'C'
    CALLP0    TX_CH
    MOVLW   ','
    CALLP0    TX_CH
    MOVLW   'L'             ; L = locked, U = unlocked, O = lid open
    BTFSS   F_LOCKED
    MOVLW   'U'
    BTFSC   F_LIDOPEN
    MOVLW   'O'
    CALLP0    TX_CH
    CALLP0    LOG_END
    RETURN

CMD_F:
    MOVLW   00001000B       ; toggle F_FAST (FLAGS2 bit 3)
    XORWF   FLAGS2,F
    FLOG     S_FASTL
    MOVLW   '0'
    BTFSC   F_FAST
    MOVLW   '1'
    CALLP0    TX_CH
    CALLP0    LOG_END
    RETURN

#if SIM_CARDS == 1
CMD_K:                      ; K,U or K,C: a virtual card tap
    MOVLW   2
    CALL    LINE_AT & 0x7FF
    MOVWF   TMP
    BCF     F_SIMC
    XORLW   'C'
    BTFSC   ZERO
    BSF     F_SIMC
    BSF     F_SIMCARD
    RETURN
CMD_Y:                      ; Y,k: a virtual key press
    MOVLW   2
    CALL    LINE_AT & 0x7FF
    MOVWF   SIM_KEY
    RETURN
#endif

CMD_D:                      ; D,hhmm (carer session)
    BTFSS   F_SESSION
    GOTO    CMD_DENIED & 0x7FF
    MOVLW   6
    XORWF   LINE_LEN,W
    BTFSS   ZERO
    GOTO    CMD_ERR & 0x7FF
    MOVLW   2
    CALL    GET2 & 0x7FF
    MOVWF   D_HUND
    MOVLW   24
    SUBWF   D_HUND,W
    BTFSC   CARRY
    GOTO    CMD_ERR & 0x7FF
    MOVLW   4
    CALL    GET2 & 0x7FF
    MOVWF   D_TENS
    MOVLW   60
    SUBWF   D_TENS,W
    BTFSC   CARRY
    GOTO    CMD_ERR & 0x7FF
    MOVF    D_HUND,W
    MOVWF   DOSE_H
    MOVWF   EE_VAL
    MOVLW   E_DOSEH
    CALLP0    EE_WRITE
    MOVF    D_TENS,W
    MOVWF   DOSE_M
    MOVWF   EE_VAL
    MOVLW   E_DOSEM
    CALLP0    EE_WRITE
    CALLP0    EE_SUMSAVE
    CALLP0    DOSE_TO_M
    GOTO    CMD_OK & 0x7FF

CMD_N:                      ; N,n (carer session)
    BTFSS   F_SESSION
    GOTO    CMD_DENIED & 0x7FF
    MOVLW   2
    CALL    LINE_AT & 0x7FF
    ADDLW   -'1'            ; 0-8 for 1-9 pills
    MOVWF   TMP
    MOVLW   9
    SUBWF   TMP,W
    BTFSC   CARRY
    GOTO    CMD_ERR & 0x7FF
    INCF    TMP,W
    MOVWF   PILLS
    MOVWF   EE_VAL
    MOVLW   E_PILLS
    CALLP0    EE_WRITE
    CALLP0    EE_SUMSAVE
    GOTO    CMD_OK & 0x7FF

CMD_P:                      ; P,nnnn (carer session)
    BTFSS   F_SESSION
    GOTO    CMD_DENIED & 0x7FF
    MOVLW   6
    XORWF   LINE_LEN,W
    BTFSS   ZERO
    GOTO    CMD_ERR & 0x7FF
    CLRF    TMP2            ; check all four are digits first
CP_CHK:
    MOVF    TMP2,W
    ADDLW   2
    CALL    LINE_AT & 0x7FF
    ADDLW   -'0'
    SUBLW   9
    BTFSS   CARRY
    GOTO    CMD_ERR & 0x7FF
    INCF    TMP2,F
    MOVLW   4
    XORWF   TMP2,W
    BTFSS   ZERO
    GOTO    CP_CHK & 0x7FF
    CLRF    TMP2
CP_SAVE:
    MOVF    TMP2,W
    ADDLW   2
    CALL    LINE_AT & 0x7FF
    MOVWF   EE_VAL
    MOVF    TMP2,W
    ADDLW   E_PIN
    CALLP0    EE_WRITE
    INCF    TMP2,F
    MOVLW   4
    XORWF   TMP2,W
    BTFSS   ZERO
    GOTO    CP_SAVE & 0x7FF
    CALLP0    EE_SUMSAVE
    GOTO    CMD_OK & 0x7FF

CMD_L:                      ; LU / LC (carer session)
    BTFSS   F_SESSION
    GOTO    CMD_DENIED & 0x7FF
    MOVLW   1
    CALL    LINE_AT & 0x7FF
    MOVWF   TMP
    BCF     F_LEARNC
    XORLW   'C'
    BTFSC   ZERO
    BSF     F_LEARNC
    MOVF    TMP,W
    XORLW   'U'
    BTFSC   ZERO
    GOTO    CL_GO & 0x7FF
    BTFSS   F_LEARNC
    GOTO    CMD_ERR & 0x7FF
CL_GO:
    BSF     F_LEARN
    BSF     F_REDRAW
    MOVLW   60
    MOVWF   T_SESS
    GOTO    CMD_OK & 0x7FF

CMD_X:                      ; X (carer session)
    BTFSS   F_SESSION
    GOTO    CMD_DENIED & 0x7FF
    CALL    CARD_CLEAR & 0x7FF
    GOTO    CMD_OK & 0x7FF



EE_LOAD:                    ; settings into RAM; defaults if blank or damaged
    MOVLW   E_MAGIC
    CALLP0    EE_READ
    XORLW   EE_MAGIC
    BTFSS   ZERO
    GOTO    EL_DEFAULTS & 0x7FF
    CALLP0    EE_SUM
    MOVWF   NUM_TMP
    MOVLW   E_SUM
    CALLP0    EE_READ
    XORWF   NUM_TMP,W
    BTFSC   ZERO
    GOTO    EL_READ & 0x7FF
EL_DEFAULTS:                ; safe defaults: not homed, so no dose moves
    FEE_PUT  E_PIN, '1'
    FEE_PUT  E_PIN+1, '2'
    FEE_PUT  E_PIN+2, '3'
    FEE_PUT  E_PIN+3, '4'
    FEE_PUT  E_DOSEH, 8
    FEE_PUT  E_DOSEM, 0
    FEE_PUT  E_PILLS, 3
    FEE_PUT  E_SLOT, 0
    FEE_PUT  E_BUSY, 0
    FEE_PUT  E_LASTDAY, 0xFF
    FEE_PUT  E_LOCKLVL, 0
    FEE_PUT  0x0C, 0
    FEE_PUT  0x0D, 0
    FEE_PUT  0x0E, 0
    FEE_PUT  E_MAGIC, EE_MAGIC
    CALLP0    EE_SUMSAVE
    CALL    CARD_CLEAR & 0x7FF
    FLOG     S_EEDEF
    CALLP0    LOG_END
EL_READ:
    MOVLW   E_DOSEH
    CALLP0    EE_READ
    MOVWF   DOSE_H
    MOVLW   E_DOSEM
    CALLP0    EE_READ
    MOVWF   DOSE_M
    MOVLW   E_PILLS
    CALLP0    EE_READ
    MOVWF   PILLS
    MOVLW   E_SLOT
    CALLP0    EE_READ
    MOVWF   SLOT
    MOVLW   E_LASTDAY
    CALLP0    EE_READ
    MOVWF   LAST_DAY
    MOVLW   E_LOCKLVL
    CALLP0    EE_READ
    MOVWF   LOCK_LEVEL
    CALLP0    DOSE_TO_M
    MOVF    LOCK_LEVEL,W    ; a reset does not lift a PIN lockout
    BTFSC   ZERO
    RETURN
    MOVLW   60
    MOVWF   T_LOCK_LO
    CLRF    T_LOCK_HI
    RETURN


; ---- card table in EEPROM: 4 entries of (role, UID0-UID3) ----
CARD_ADDR:                  ; W = E_CARDS + 5 x W
    MOVWF   NUM_TMP
    ADDWF   NUM_TMP,W
    ADDWF   NUM_TMP,W
    ADDWF   NUM_TMP,W
    ADDWF   NUM_TMP,W
    ADDLW   E_CARDS
    RETURN

CARD_FIND:                  ; W = role of UID[] (0 = unknown), CARD_SLOT
    CLRF    CARD_SLOT
CF_LOOP:
    MOVF    CARD_SLOT,W
    CALL    CARD_ADDR & 0x7FF
    MOVWF   TMP2            ; running EEPROM address
    CALLP0    EE_READ
    MOVWF   CARD_ROLE
    MOVF    CARD_ROLE,F
    BTFSC   ZERO
    GOTO    CF_NEXT & 0x7FF    ; empty entry
    CLRF    CNT
CF_CMP:
    INCF    TMP2,F
    MOVF    TMP2,W
    CALLP0    EE_READ
    MOVWF   TMP
    MOVF    CNT,W
    ADDLW   UID
    MOVWF   FSR
    BCF     STATUS,7
    MOVF    INDF,W
    XORWF   TMP,W
    BTFSS   ZERO
    GOTO    CF_NEXT & 0x7FF
    INCF    CNT,F
    MOVLW   4
    XORWF   CNT,W
    BTFSS   ZERO
    GOTO    CF_CMP & 0x7FF
    MOVF    CARD_ROLE,W     ; all four bytes match
    RETURN
CF_NEXT:
    INCF    CARD_SLOT,F
    MOVLW   4
    XORWF   CARD_SLOT,W
    BTFSS   ZERO
    GOTO    CF_LOOP & 0x7FF
    RETLW   0

CARD_ADD:                   ; W = role; stores UID[]. W = 0 when full
    MOVWF   KEY
    CALL    CARD_FIND & 0x7FF    ; already stored? then update its role
    IORLW   0
    BTFSS   ZERO
    GOTO    CA_WRITE & 0x7FF
    CLRF    CARD_SLOT       ; else the first empty entry
CA_FREE:
    MOVF    CARD_SLOT,W
    CALL    CARD_ADDR & 0x7FF
    CALLP0    EE_READ
    IORLW   0
    BTFSC   ZERO
    GOTO    CA_WRITE & 0x7FF
    INCF    CARD_SLOT,F
    MOVLW   4
    XORWF   CARD_SLOT,W
    BTFSS   ZERO
    GOTO    CA_FREE & 0x7FF
    RETLW   0
CA_WRITE:
    MOVF    CARD_SLOT,W
    CALL    CARD_ADDR & 0x7FF
    MOVWF   TMP2
    MOVF    KEY,W
    MOVWF   EE_VAL
    MOVF    TMP2,W
    CALLP0    EE_WRITE    ; role
    CLRF    CNT
CA_UID:
    INCF    TMP2,F
    MOVF    CNT,W
    ADDLW   UID
    MOVWF   FSR
    BCF     STATUS,7
    MOVF    INDF,W
    MOVWF   EE_VAL
    MOVF    TMP2,W
    CALLP0    EE_WRITE
    INCF    CNT,F
    MOVLW   4
    XORWF   CNT,W
    BTFSS   ZERO
    GOTO    CA_UID & 0x7FF
    RETLW   1

CARD_CLEAR:                 ; remove every card
    CLRF    CNT
CC_LOOP:
    MOVF    CNT,W
    CALL    CARD_ADDR & 0x7FF
    CLRF    EE_VAL
    CALLP0    EE_WRITE
    INCF    CNT,F
    MOVLW   4
    XORWF   CNT,W
    BTFSS   ZERO
    GOTO    CC_LOOP & 0x7FF
    RETURN

HAS_CARER:                  ; Z = 1 when no carer card is stored
    CLRF    CNT
HC_LOOP:
    MOVF    CNT,W
    CALL    CARD_ADDR & 0x7FF
    CALLP0    EE_READ
    XORLW   2
    BTFSC   ZERO
    GOTO    HC_YES & 0x7FF
    INCF    CNT,F
    MOVLW   4
    XORWF   CNT,W
    BTFSS   ZERO
    GOTO    HC_LOOP & 0x7FF
    RETURN                  ; Z = 1 from the last XORWF
HC_YES:
    MOVLW   1
    IORLW   0               ; Z = 0
    RETURN

UID_SAME:                   ; Z = 1 when UID[] equals LAST_UID[]
    CLRF    CNT
US_LOOP:
    MOVF    CNT,W
    ADDLW   UID
    MOVWF   FSR
    BCF     STATUS,7
    MOVF    INDF,W
    MOVWF   TMP
    MOVLW   LAST_UID - UID
    ADDWF   FSR,F
    MOVF    INDF,W
    XORWF   TMP,W
    BTFSS   ZERO
    RETURN
    INCF    CNT,F
    MOVLW   4
    XORWF   CNT,W
    BTFSS   ZERO
    GOTO    US_LOOP & 0x7FF
    RETURN

UID_KEEP:                   ; LAST_UID[] = UID[]
    CLRF    CNT
UK_LOOP:
    MOVF    CNT,W
    ADDLW   UID
    MOVWF   FSR
    BCF     STATUS,7
    MOVF    INDF,W
    MOVWF   TMP
    MOVLW   LAST_UID - UID
    ADDWF   FSR,F
    MOVF    TMP,W
    MOVWF   INDF
    INCF    CNT,F
    MOVLW   4
    XORWF   CNT,W
    BTFSS   ZERO
    GOTO    UK_LOOP & 0x7FF
    RETURN


; cross-page stubs
XP1_4:
    CALLP0   SERVO_UNLOCK
    RETURN
XP1_5:
    CALLP0   ENTER_SETUP
    RETURN

; =========================================================================
; Text in program memory, one RETLW per character, read by FLASH_RD.
; Each string ends in RETLW 0. LCD lines are at most 16 characters.
; (RETLW tables work on every PIC14 and in every simulator; reading
; program memory through EECON1 does not work in SimulIDE.)
; =========================================================================
    ORG     0x1000
S_TITLE:                ; "CARECAROUSEL"
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'E'
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'O'
    RETLW   'U'
    RETLW   'S'
    RETLW   'E'
    RETLW   'L'
    RETLW   0
S_START:                ; "STARTING..."
    RETLW   'S'
    RETLW   'T'
    RETLW   'A'
    RETLW   'R'
    RETLW   'T'
    RETLW   'I'
    RETLW   'N'
    RETLW   'G'
    RETLW   '.'
    RETLW   '.'
    RETLW   '.'
    RETLW   0
S_SETCLK:               ; "SET THE CLOCK"
    RETLW   'S'
    RETLW   'E'
    RETLW   'T'
    RETLW   ' '
    RETLW   'T'
    RETLW   'H'
    RETLW   'E'
    RETLW   ' '
    RETLW   'C'
    RETLW   'L'
    RETLW   'O'
    RETLW   'C'
    RETLW   'K'
    RETLW   0
S_FROMPC:               ; "FROM THE PC"
    RETLW   'F'
    RETLW   'R'
    RETLW   'O'
    RETLW   'M'
    RETLW   ' '
    RETLW   'T'
    RETLW   'H'
    RETLW   'E'
    RETLW   ' '
    RETLW   'P'
    RETLW   'C'
    RETLW   0
S_REFILL:               ; "REFILL NEEDED"
    RETLW   'R'
    RETLW   'E'
    RETLW   'F'
    RETLW   'I'
    RETLW   'L'
    RETLW   'L'
    RETLW   ' '
    RETLW   'N'
    RETLW   'E'
    RETLW   'E'
    RETLW   'D'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_CARERINF:             ; "CARER INFORMED"
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'E'
    RETLW   'R'
    RETLW   ' '
    RETLW   'I'
    RETLW   'N'
    RETLW   'F'
    RETLW   'O'
    RETLW   'R'
    RETLW   'M'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_NEXTDOSE:             ; "NEXT DOSE "
    RETLW   'N'
    RETLW   'E'
    RETLW   'X'
    RETLW   'T'
    RETLW   ' '
    RETLW   'D'
    RETLW   'O'
    RETLW   'S'
    RETLW   'E'
    RETLW   ' '
    RETLW   0
S_NOW:                  ; "NOW "
    RETLW   'N'
    RETLW   'O'
    RETLW   'W'
    RETLW   ' '
    RETLW   0
S_TEQ:                  ; "  T "
    RETLW   ' '
    RETLW   ' '
    RETLW   'T'
    RETLW   ' '
    RETLW   0
S_TAPCARD:              ; "TAP YOUR CARD"
    RETLW   'T'
    RETLW   'A'
    RETLW   'P'
    RETLW   ' '
    RETLW   'Y'
    RETLW   'O'
    RETLW   'U'
    RETLW   'R'
    RETLW   ' '
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'D'
    RETLW   0
S_FORPILLS:             ; "FOR YOUR PILLS"
    RETLW   'F'
    RETLW   'O'
    RETLW   'R'
    RETLW   ' '
    RETLW   'Y'
    RETLW   'O'
    RETLW   'U'
    RETLW   'R'
    RETLW   ' '
    RETLW   'P'
    RETLW   'I'
    RETLW   'L'
    RETLW   'L'
    RETLW   'S'
    RETLW   0
S_MISSED:               ; "DOSE MISSED"
    RETLW   'D'
    RETLW   'O'
    RETLW   'S'
    RETLW   'E'
    RETLW   ' '
    RETLW   'M'
    RETLW   'I'
    RETLW   'S'
    RETLW   'S'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_CLOSELID:             ; "CLOSE THE LID"
    RETLW   'C'
    RETLW   'L'
    RETLW   'O'
    RETLW   'S'
    RETLW   'E'
    RETLW   ' '
    RETLW   'T'
    RETLW   'H'
    RETLW   'E'
    RETLW   ' '
    RETLW   'L'
    RETLW   'I'
    RETLW   'D'
    RETLW   0
S_BLANK:                ; ""
    RETLW   0
S_DISPENSING:           ; "DISPENSING..."
    RETLW   'D'
    RETLW   'I'
    RETLW   'S'
    RETLW   'P'
    RETLW   'E'
    RETLW   'N'
    RETLW   'S'
    RETLW   'I'
    RETLW   'N'
    RETLW   'G'
    RETLW   '.'
    RETLW   '.'
    RETLW   '.'
    RETLW   0
S_PLEASEWAIT:           ; "PLEASE WAIT"
    RETLW   'P'
    RETLW   'L'
    RETLW   'E'
    RETLW   'A'
    RETLW   'S'
    RETLW   'E'
    RETLW   ' '
    RETLW   'W'
    RETLW   'A'
    RETLW   'I'
    RETLW   'T'
    RETLW   0
S_TAKEPILLS:            ; "TAKE YOUR PILLS"
    RETLW   'T'
    RETLW   'A'
    RETLW   'K'
    RETLW   'E'
    RETLW   ' '
    RETLW   'Y'
    RETLW   'O'
    RETLW   'U'
    RETLW   'R'
    RETLW   ' '
    RETLW   'P'
    RETLW   'I'
    RETLW   'L'
    RETLW   'L'
    RETLW   'S'
    RETLW   0
S_COUNTED:              ; "COUNTED "
    RETLW   'C'
    RETLW   'O'
    RETLW   'U'
    RETLW   'N'
    RETLW   'T'
    RETLW   'E'
    RETLW   'D'
    RETLW   ' '
    RETLW   0
S_OF:                   ; " OF "
    RETLW   ' '
    RETLW   'O'
    RETLW   'F'
    RETLW   ' '
    RETLW   0
S_SEECARER:             ; "SEE YOUR CARER"
    RETLW   'S'
    RETLW   'E'
    RETLW   'E'
    RETLW   ' '
    RETLW   'Y'
    RETLW   'O'
    RETLW   'U'
    RETLW   'R'
    RETLW   ' '
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'E'
    RETLW   'R'
    RETLW   0
S_DOSEPROB:             ; "DOSE PROBLEM"
    RETLW   'D'
    RETLW   'O'
    RETLW   'S'
    RETLW   'E'
    RETLW   ' '
    RETLW   'P'
    RETLW   'R'
    RETLW   'O'
    RETLW   'B'
    RETLW   'L'
    RETLW   'E'
    RETLW   'M'
    RETLW   0
S_SETUP1:               ; "SETUP: TAP THE"
    RETLW   'S'
    RETLW   'E'
    RETLW   'T'
    RETLW   'U'
    RETLW   'P'
    RETLW   ':'
    RETLW   ' '
    RETLW   'T'
    RETLW   'A'
    RETLW   'P'
    RETLW   ' '
    RETLW   'T'
    RETLW   'H'
    RETLW   'E'
    RETLW   0
S_SETUP2:               ; "CARER CARD"
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'E'
    RETLW   'R'
    RETLW   ' '
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'D'
    RETLW   0
S_LOCKEDOUT:            ; "PIN LOCKED"
    RETLW   'P'
    RETLW   'I'
    RETLW   'N'
    RETLW   ' '
    RETLW   'L'
    RETLW   'O'
    RETLW   'C'
    RETLW   'K'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_TRYLATER:             ; "TRY AGAIN LATER"
    RETLW   'T'
    RETLW   'R'
    RETLW   'Y'
    RETLW   ' '
    RETLW   'A'
    RETLW   'G'
    RETLW   'A'
    RETLW   'I'
    RETLW   'N'
    RETLW   ' '
    RETLW   'L'
    RETLW   'A'
    RETLW   'T'
    RETLW   'E'
    RETLW   'R'
    RETLW   0
S_ENTERPIN:             ; "ENTER PIN  #=OK"
    RETLW   'E'
    RETLW   'N'
    RETLW   'T'
    RETLW   'E'
    RETLW   'R'
    RETLW   ' '
    RETLW   'P'
    RETLW   'I'
    RETLW   'N'
    RETLW   ' '
    RETLW   ' '
    RETLW   '#'
    RETLW   '='
    RETLW   'O'
    RETLW   'K'
    RETLW   0
S_WRONGPIN:             ; "WRONG PIN"
    RETLW   'W'
    RETLW   'R'
    RETLW   'O'
    RETLW   'N'
    RETLW   'G'
    RETLW   ' '
    RETLW   'P'
    RETLW   'I'
    RETLW   'N'
    RETLW   0
S_TAPNEW:               ; "TAP THE NEW CARD"
    RETLW   'T'
    RETLW   'A'
    RETLW   'P'
    RETLW   ' '
    RETLW   'T'
    RETLW   'H'
    RETLW   'E'
    RETLW   ' '
    RETLW   'N'
    RETLW   'E'
    RETLW   'W'
    RETLW   ' '
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'D'
    RETLW   0
S_MENU1:                ; "1 OPEN LID"
    RETLW   '1'
    RETLW   ' '
    RETLW   'O'
    RETLW   'P'
    RETLW   'E'
    RETLW   'N'
    RETLW   ' '
    RETLW   'L'
    RETLW   'I'
    RETLW   'D'
    RETLW   0
S_MENU2:                ; "2 REFILL  D EXIT"
    RETLW   '2'
    RETLW   ' '
    RETLW   'R'
    RETLW   'E'
    RETLW   'F'
    RETLW   'I'
    RETLW   'L'
    RETLW   'L'
    RETLW   ' '
    RETLW   ' '
    RETLW   'D'
    RETLW   ' '
    RETLW   'E'
    RETLW   'X'
    RETLW   'I'
    RETLW   'T'
    RETLW   0
S_LIDUNLOCKED:          ; "LID UNLOCKED"
    RETLW   'L'
    RETLW   'I'
    RETLW   'D'
    RETLW   ' '
    RETLW   'U'
    RETLW   'N'
    RETLW   'L'
    RETLW   'O'
    RETLW   'C'
    RETLW   'K'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_THEN2:                ; "THEN PRESS 2"
    RETLW   'T'
    RETLW   'H'
    RETLW   'E'
    RETLW   'N'
    RETLW   ' '
    RETLW   'P'
    RETLW   'R'
    RETLW   'E'
    RETLW   'S'
    RETLW   'S'
    RETLW   ' '
    RETLW   '2'
    RETLW   0
S_HOMING:               ; "HOMING..."
    RETLW   'H'
    RETLW   'O'
    RETLW   'M'
    RETLW   'I'
    RETLW   'N'
    RETLW   'G'
    RETLW   '.'
    RETLW   '.'
    RETLW   '.'
    RETLW   0
S_REFILLED:             ; "REFILL DONE"
    RETLW   'R'
    RETLW   'E'
    RETLW   'F'
    RETLW   'I'
    RETLW   'L'
    RETLW   'L'
    RETLW   ' '
    RETLW   'D'
    RETLW   'O'
    RETLW   'N'
    RETLW   'E'
    RETLW   0
S_NEXTSLOT1:            ; "NEXT: SLOT 1"
    RETLW   'N'
    RETLW   'E'
    RETLW   'X'
    RETLW   'T'
    RETLW   ':'
    RETLW   ' '
    RETLW   'S'
    RETLW   'L'
    RETLW   'O'
    RETLW   'T'
    RETLW   ' '
    RETLW   '1'
    RETLW   0
S_HOMEERR:              ; "HOME NOT FOUND"
    RETLW   'H'
    RETLW   'O'
    RETLW   'M'
    RETLW   'E'
    RETLW   ' '
    RETLW   'N'
    RETLW   'O'
    RETLW   'T'
    RETLW   ' '
    RETLW   'F'
    RETLW   'O'
    RETLW   'U'
    RETLW   'N'
    RETLW   'D'
    RETLW   0
S_CHECKSENS:            ; "CHECK SENSOR"
    RETLW   'C'
    RETLW   'H'
    RETLW   'E'
    RETLW   'C'
    RETLW   'K'
    RETLW   ' '
    RETLW   'S'
    RETLW   'E'
    RETLW   'N'
    RETLW   'S'
    RETLW   'O'
    RETLW   'R'
    RETLW   0
S_HELPSENT:             ; "HELP SENT"
    RETLW   'H'
    RETLW   'E'
    RETLW   'L'
    RETLW   'P'
    RETLW   ' '
    RETLW   'S'
    RETLW   'E'
    RETLW   'N'
    RETLW   'T'
    RETLW   0
S_TODAY:                ; "TODAY"
    RETLW   'T'
    RETLW   'O'
    RETLW   'D'
    RETLW   'A'
    RETLW   'Y'
    RETLW   0
S_TOMORROW:             ; "TOMORROW"
    RETLW   'T'
    RETLW   'O'
    RETLW   'M'
    RETLW   'O'
    RETLW   'R'
    RETLW   'R'
    RETLW   'O'
    RETLW   'W'
    RETLW   0
S_TAMPERA:              ; "TAMPER ALARM"
    RETLW   'T'
    RETLW   'A'
    RETLW   'M'
    RETLW   'P'
    RETLW   'E'
    RETLW   'R'
    RETLW   ' '
    RETLW   'A'
    RETLW   'L'
    RETLW   'A'
    RETLW   'R'
    RETLW   'M'
    RETLW   0
S_LIDFORCED:            ; "LID FORCED OPEN"
    RETLW   'L'
    RETLW   'I'
    RETLW   'D'
    RETLW   ' '
    RETLW   'F'
    RETLW   'O'
    RETLW   'R'
    RETLW   'C'
    RETLW   'E'
    RETLW   'D'
    RETLW   ' '
    RETLW   'O'
    RETLW   'P'
    RETLW   'E'
    RETLW   'N'
    RETLW   0
S_UNKCARD:              ; "UNKNOWN CARD"
    RETLW   'U'
    RETLW   'N'
    RETLW   'K'
    RETLW   'N'
    RETLW   'O'
    RETLW   'W'
    RETLW   'N'
    RETLW   ' '
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'D'
    RETLW   0
S_NOTYET:               ; "NOT YET"
    RETLW   'N'
    RETLW   'O'
    RETLW   'T'
    RETLW   ' '
    RETLW   'Y'
    RETLW   'E'
    RETLW   'T'
    RETLW   0
S_TAKEN1:               ; "DOSE ALREADY"
    RETLW   'D'
    RETLW   'O'
    RETLW   'S'
    RETLW   'E'
    RETLW   ' '
    RETLW   'A'
    RETLW   'L'
    RETLW   'R'
    RETLW   'E'
    RETLW   'A'
    RETLW   'D'
    RETLW   'Y'
    RETLW   0
S_TAKEN2:               ; "TAKEN TODAY"
    RETLW   'T'
    RETLW   'A'
    RETLW   'K'
    RETLW   'E'
    RETLW   'N'
    RETLW   ' '
    RETLW   'T'
    RETLW   'O'
    RETLW   'D'
    RETLW   'A'
    RETLW   'Y'
    RETLW   0
S_CARDSAVED:            ; "CARER CARD SAVED"
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'E'
    RETLW   'R'
    RETLW   ' '
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'D'
    RETLW   ' '
    RETLW   'S'
    RETLW   'A'
    RETLW   'V'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_PINDEF:               ; "PIN IS 1234"
    RETLW   'P'
    RETLW   'I'
    RETLW   'N'
    RETLW   ' '
    RETLW   'I'
    RETLW   'S'
    RETLW   ' '
    RETLW   '1'
    RETLW   '2'
    RETLW   '3'
    RETLW   '4'
    RETLW   0
S_KEYMAP:               ; "123A456B789C*0#D"
    RETLW   '1'
    RETLW   '2'
    RETLW   '3'
    RETLW   'A'
    RETLW   '4'
    RETLW   '5'
    RETLW   '6'
    RETLW   'B'
    RETLW   '7'
    RETLW   '8'
    RETLW   '9'
    RETLW   'C'
    RETLW   '*'
    RETLW   '0'
    RETLW   '#'
    RETLW   'D'
    RETLW   0
S_DAYS:                 ; "MONTUEWEDTHUFRISATSUN"
    RETLW   'M'
    RETLW   'O'
    RETLW   'N'
    RETLW   'T'
    RETLW   'U'
    RETLW   'E'
    RETLW   'W'
    RETLW   'E'
    RETLW   'D'
    RETLW   'T'
    RETLW   'H'
    RETLW   'U'
    RETLW   'F'
    RETLW   'R'
    RETLW   'I'
    RETLW   'S'
    RETLW   'A'
    RETLW   'T'
    RETLW   'S'
    RETLW   'U'
    RETLW   'N'
    RETLW   0

; log line keywords (the PC side)
S_FAULTRST:             ; "FAULT,RESET"
    RETLW   'F'
    RETLW   'A'
    RETLW   'U'
    RETLW   'L'
    RETLW   'T'
    RETLW   ','
    RETLW   'R'
    RETLW   'E'
    RETLW   'S'
    RETLW   'E'
    RETLW   'T'
    RETLW   0
S_TEMPEQ:               ; "TEMP,"
    RETLW   'T'
    RETLW   'E'
    RETLW   'M'
    RETLW   'P'
    RETLW   ','
    RETLW   0
S_DUEL:                 ; "DUE"
    RETLW   'D'
    RETLW   'U'
    RETLW   'E'
    RETLW   0
S_MISSEDL:              ; "MISSED"
    RETLW   'M'
    RETLW   'I'
    RETLW   'S'
    RETLW   'S'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_FAULTEMPTY:           ; "FAULT,EMPTY"
    RETLW   'F'
    RETLW   'A'
    RETLW   'U'
    RETLW   'L'
    RETLW   'T'
    RETLW   ','
    RETLW   'E'
    RETLW   'M'
    RETLW   'P'
    RETLW   'T'
    RETLW   'Y'
    RETLW   0
S_DISPL:                ; "DISP"
    RETLW   'D'
    RETLW   'I'
    RETLW   'S'
    RETLW   'P'
    RETLW   0
S_PINFAIL:              ; "PINFAIL"
    RETLW   'P'
    RETLW   'I'
    RETLW   'N'
    RETLW   'F'
    RETLW   'A'
    RETLW   'I'
    RETLW   'L'
    RETLW   0
S_LOCKOUTL:             ; "LOCKOUT"
    RETLW   'L'
    RETLW   'O'
    RETLW   'C'
    RETLW   'K'
    RETLW   'O'
    RETLW   'U'
    RETLW   'T'
    RETLW   0
S_CARERIN:              ; "CARER,IN"
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'E'
    RETLW   'R'
    RETLW   ','
    RETLW   'I'
    RETLW   'N'
    RETLW   0
S_REFILLOK:             ; "REFILL,OK"
    RETLW   'R'
    RETLW   'E'
    RETLW   'F'
    RETLW   'I'
    RETLW   'L'
    RETLW   'L'
    RETLW   ','
    RETLW   'O'
    RETLW   'K'
    RETLW   0
S_HOMEFAIL:             ; "FAULT,HOME"
    RETLW   'F'
    RETLW   'A'
    RETLW   'U'
    RETLW   'L'
    RETLW   'T'
    RETLW   ','
    RETLW   'H'
    RETLW   'O'
    RETLW   'M'
    RETLW   'E'
    RETLW   0
S_CAREROUT:             ; "CARER,OUT"
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'E'
    RETLW   'R'
    RETLW   ','
    RETLW   'O'
    RETLW   'U'
    RETLW   'T'
    RETLW   0
S_HELPL:                ; "HELP"
    RETLW   'H'
    RETLW   'E'
    RETLW   'L'
    RETLW   'P'
    RETLW   0
S_LIDCLOSED:            ; "LID,CLOSED"
    RETLW   'L'
    RETLW   'I'
    RETLW   'D'
    RETLW   ','
    RETLW   'C'
    RETLW   'L'
    RETLW   'O'
    RETLW   'S'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_LIDOPENL:             ; "LID,OPEN"
    RETLW   'L'
    RETLW   'I'
    RETLW   'D'
    RETLW   ','
    RETLW   'O'
    RETLW   'P'
    RETLW   'E'
    RETLW   'N'
    RETLW   0
S_TAMPER:               ; "TAMPER"
    RETLW   'T'
    RETLW   'A'
    RETLW   'M'
    RETLW   'P'
    RETLW   'E'
    RETLW   'R'
    RETLW   0
S_LIDLOCKED:            ; "LID,LOCKED"
    RETLW   'L'
    RETLW   'I'
    RETLW   'D'
    RETLW   ','
    RETLW   'L'
    RETLW   'O'
    RETLW   'C'
    RETLW   'K'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_LIDUNLOCKL:           ; "LID,UNLOCKED"
    RETLW   'L'
    RETLW   'I'
    RETLW   'D'
    RETLW   ','
    RETLW   'U'
    RETLW   'N'
    RETLW   'L'
    RETLW   'O'
    RETLW   'C'
    RETLW   'K'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_CARDUNK:              ; "CARD,UNKNOWN"
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'D'
    RETLW   ','
    RETLW   'U'
    RETLW   'N'
    RETLW   'K'
    RETLW   'N'
    RETLW   'O'
    RETLW   'W'
    RETLW   'N'
    RETLW   0
S_EARLY:                ; "EARLY"
    RETLW   'E'
    RETLW   'A'
    RETLW   'R'
    RETLW   'L'
    RETLW   'Y'
    RETLW   0
S_CARDCARER:            ; "CARD,CARER,SAVED"
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'D'
    RETLW   ','
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'E'
    RETLW   'R'
    RETLW   ','
    RETLW   'S'
    RETLW   'A'
    RETLW   'V'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_CARDSAVEDL:           ; "CARD,SAVED,"
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'D'
    RETLW   ','
    RETLW   'S'
    RETLW   'A'
    RETLW   'V'
    RETLW   'E'
    RETLW   'D'
    RETLW   ','
    RETLW   0
S_CARDFULL:             ; "CARD,FULL"
    RETLW   'C'
    RETLW   'A'
    RETLW   'R'
    RETLW   'D'
    RETLW   ','
    RETLW   'F'
    RETLW   'U'
    RETLW   'L'
    RETLW   'L'
    RETLW   0
S_ERR:                  ; "ERR"
    RETLW   'E'
    RETLW   'R'
    RETLW   'R'
    RETLW   0
S_DENIED:               ; "DENIED"
    RETLW   'D'
    RETLW   'E'
    RETLW   'N'
    RETLW   'I'
    RETLW   'E'
    RETLW   'D'
    RETLW   0
S_OK:                   ; "OK"
    RETLW   'O'
    RETLW   'K'
    RETLW   0
S_TIMEL:                ; "TIME"
    RETLW   'T'
    RETLW   'I'
    RETLW   'M'
    RETLW   'E'
    RETLW   0
S_STATUSL:              ; "STATUS"
    RETLW   'S'
    RETLW   'T'
    RETLW   'A'
    RETLW   'T'
    RETLW   'U'
    RETLW   'S'
    RETLW   0
S_FASTL:                ; "FAST,"
    RETLW   'F'
    RETLW   'A'
    RETLW   'S'
    RETLW   'T'
    RETLW   ','
    RETLW   0
S_RESETL:               ; "RESET,"
    RETLW   'R'
    RETLW   'E'
    RETLW   'S'
    RETLW   'E'
    RETLW   'T'
    RETLW   ','
    RETLW   0
S_RMCLR:                ; "MCLR"
    RETLW   'M'
    RETLW   'C'
    RETLW   'L'
    RETLW   'R'
    RETLW   0
S_RPOR:                 ; "POWER"
    RETLW   'P'
    RETLW   'O'
    RETLW   'W'
    RETLW   'E'
    RETLW   'R'
    RETLW   0
S_RBOR:                 ; "BROWNOUT"
    RETLW   'B'
    RETLW   'R'
    RETLW   'O'
    RETLW   'W'
    RETLW   'N'
    RETLW   'O'
    RETLW   'U'
    RETLW   'T'
    RETLW   0
S_RWDT:                 ; "WATCHDOG"
    RETLW   'W'
    RETLW   'A'
    RETLW   'T'
    RETLW   'C'
    RETLW   'H'
    RETLW   'D'
    RETLW   'O'
    RETLW   'G'
    RETLW   0
S_READY:                ; "READY"
    RETLW   'R'
    RETLW   'E'
    RETLW   'A'
    RETLW   'D'
    RETLW   'Y'
    RETLW   0
S_EEDEF:                ; "EEPROM,DEFAULTS"
    RETLW   'E'
    RETLW   'E'
    RETLW   'P'
    RETLW   'R'
    RETLW   'O'
    RETLW   'M'
    RETLW   ','
    RETLW   'D'
    RETLW   'E'
    RETLW   'F'
    RETLW   'A'
    RETLW   'U'
    RETLW   'L'
    RETLW   'T'
    RETLW   'S'
    RETLW   0
S_HEAT:                 ; "HEAT,"
    RETLW   'H'
    RETLW   'E'
    RETLW   'A'
    RETLW   'T'
    RETLW   ','
    RETLW   0
S_COLD:                 ; "COLD,"
    RETLW   'C'
    RETLW   'O'
    RETLW   'L'
    RETLW   'D'
    RETLW   ','
    RETLW   0
S_RFIDL:                ; "RFID,"
    RETLW   'R'
    RETLW   'F'
    RETLW   'I'
    RETLW   'D'
    RETLW   ','
    RETLW   0

#if SIM_CARDS == 0
; =========================================================================
; Program-memory page 3 (0x1800-0x1FFF): the RFID driver
; =========================================================================
    ORG     0x1800
; =========================================================================
; MFRC522 RFID reader (RFID-RC522 board, 3.3 V) over bit-banged SPI
;   SDA pin = chip select (RE2), SCK = RA6, MOSI = RA7 (both through
;   2.2k/3.3k dividers), MISO = RA3 (a TTL input reads 3.3 V as 1).
;   Hardware SPI is not used: its clock pin RC3 drives the stepper.
; =========================================================================
RC_COMMAND  EQU 0x01        ; MFRC522 register addresses
RC_COMIRQ   EQU 0x04
RC_ERROR    EQU 0x06
RC_FIFODATA EQU 0x09
RC_FIFOLVL  EQU 0x0A
RC_BITFRAME EQU 0x0D
RC_MODE     EQU 0x11
RC_TXCTRL   EQU 0x14
RC_TXASK    EQU 0x15
RC_TMODE    EQU 0x2A
RC_TPRESC   EQU 0x2B
RC_TRELH    EQU 0x2C
RC_TRELL    EQU 0x2D
RC_VERSION  EQU 0x37

RCW MACRO R, V              ; MFRC522 register R = V
    MOVLW   R
    MOVWF   RC_REG
    MOVLW   V
    CALL    RC_WRITE - 0x1800
    ENDM

SPI_XFER:                   ; mode 0, MSB first: W out, W in
    MOVWF   SPI_OUT
    MOVLW   8
    MOVWF   SPI_CNT
SPI_BIT:
    BCF     RC_MOSI         ; MOSI = top bit of SPI_OUT
    BTFSC   SPI_OUT,7
    BSF     RC_MOSI
    BSF     RC_SCK          ; clock up: both sides read
    BCF     CARRY
    BTFSC   RC_MISO
    BSF     CARRY
    RLF     SPI_IN,F        ; received bit in at bit 0
    RLF     SPI_OUT,F       ; next bit to send up to bit 7
    BCF     RC_SCK          ; clock down: both sides change
    DECFSZ  SPI_CNT,F
    GOTO    SPI_BIT & 0x7FF
    MOVF    SPI_IN,W
    RETURN

RC_WRITE:                   ; register RC_REG = W
    MOVWF   TMP
    BCF     RC_NSS
    BCF     CARRY
    RLF     RC_REG,W        ; address byte: bit 7 = 0 (write),
    ANDLW   0x7E            ; bits 6-1 = register, bit 0 = 0
    CALL    SPI_XFER & 0x7FF
    MOVF    TMP,W
    CALL    SPI_XFER & 0x7FF
    BSF     RC_NSS
    RETURN

RC_READ:                    ; W = register -> W = value
    MOVWF   RC_REG
    BCF     RC_NSS
    BCF     CARRY
    RLF     RC_REG,W
    IORLW   0x80            ; bit 7 = 1 (read)
    CALL    SPI_XFER & 0x7FF
    MOVLW   0
    CALL    SPI_XFER & 0x7FF
    BSF     RC_NSS
    RETURN

RC_INIT:
    RCW     RC_COMMAND, 0x0F    ; soft reset
    CALL3P0    DELAY_20MS
    CALL3P0    DELAY_20MS
    RCW     RC_TMODE, 0x80      ; timer starts after each transmission
    RCW     RC_TPRESC, 0xA9     ; 13.56 MHz / 339 = 40 kHz: 25 us
    RCW     RC_TRELH, 0x00
    RCW     RC_TRELL, 0xC8      ; 200 x 25 us = 5 ms answer timeout
    RCW     RC_TXASK, 0x40      ; 100 % ASK modulation
    RCW     RC_MODE, 0x3D       ; CRC preset 6363h
    MOVLW   RC_TXCTRL           ; antenna on (TX1 and TX2)
    CALL    RC_READ & 0x7FF
    IORLW   0x03
    CALL    RC_WRITE & 0x7FF
    FLOG3     S_RFIDL    ; RFID,91 or 92 = a genuine chip
    MOVLW   RC_VERSION
    CALL    RC_READ & 0x7FF
    MOVWF   TMP2
    SWAPF   TMP2,W
    CALL3P0    HEXDIG
    CALL3P0    TX_CH
    MOVF    TMP2,W
    CALL3P0    HEXDIG
    CALL3P0    TX_CH
    CALL3P0    LOG_END
    RETURN

RC_READ_UID:                ; W = 1 when a card's 4-byte UID is in UID[]
    RCW     RC_COMMAND, 0x00    ; REQA (7 bits): is a card there?
    RCW     RC_COMIRQ, 0x7F
    RCW     RC_FIFOLVL, 0x80
    RCW     RC_FIFODATA, 0x26
    RCW     RC_BITFRAME, 0x07
    CALL    RC_RUN & 0x7FF
    IORLW   0
    BTFSC   ZERO
    RETLW   0
    RCW     RC_COMMAND, 0x00    ; anticollision, cascade level 1
    RCW     RC_COMIRQ, 0x7F
    RCW     RC_FIFOLVL, 0x80
    RCW     RC_FIFODATA, 0x93
    RCW     RC_FIFODATA, 0x20
    RCW     RC_BITFRAME, 0x00
    CALL    RC_RUN & 0x7FF
    IORLW   0
    BTFSC   ZERO
    RETLW   0
    MOVLW   RC_FIFOLVL          ; expect UID0-UID3 + BCC
    CALL    RC_READ & 0x7FF
    XORLW   5
    BTFSS   ZERO
    RETLW   0
    CLRF    CNT
RU_LOOP:
    MOVLW   RC_FIFODATA
    CALL    RC_READ & 0x7FF
    MOVWF   TMP
    MOVF    CNT,W
    ADDLW   UID
    MOVWF   FSR
    BCF     STATUS,7
    MOVF    TMP,W
    MOVWF   INDF
    INCF    CNT,F
    MOVLW   5
    XORWF   CNT,W
    BTFSS   ZERO
    GOTO    RU_LOOP & 0x7FF
    MOVLW   UID                 ; BCC must be the XOR of UID0-UID3
    MOVWF   FSR
    MOVF    INDF,W
    MOVWF   TMP
    XORLW   0x88                ; cascade tag: a 7-byte UID card
    BTFSC   ZERO
    RETLW   0
    INCF    FSR,F
    MOVF    INDF,W
    XORWF   TMP,F
    INCF    FSR,F
    MOVF    INDF,W
    XORWF   TMP,F
    INCF    FSR,F
    MOVF    INDF,W
    XORWF   TMP,F
    INCF    FSR,F
    MOVF    INDF,W
    XORWF   TMP,W
    BTFSS   ZERO
    RETLW   0
    RETLW   1

RC_RUN:                     ; Transceive and wait: W = 1 when a card answered
    RCW     RC_COMMAND, 0x0C    ; Transceive
    MOVLW   RC_BITFRAME         ; StartSend
    CALL    RC_READ & 0x7FF
    IORLW   0x80
    CALL    RC_WRITE & 0x7FF
    MOVLW   40                  ; backstop: about 12 ms
    MOVWF   RC_WAIT
RR_WAIT:
    MOVLW   RC_COMIRQ
    CALL    RC_READ & 0x7FF
    MOVWF   TMP2
    ANDLW   0x30                ; RxIRq or IdleIRq: finished
    BTFSS   ZERO
    GOTO    RR_DONE & 0x7FF
    BTFSC   TMP2,0              ; TimerIRq: nobody answered
    RETLW   0
    DECFSZ  RC_WAIT,F
    GOTO    RR_WAIT & 0x7FF
    RETLW   0
RR_DONE:
    MOVLW   RC_ERROR            ; buffer overflow, parity, protocol
    CALL    RC_READ & 0x7FF
    ANDLW   0x13
    BTFSS   ZERO
    RETLW   0
    RETLW   1
#endif

    END
