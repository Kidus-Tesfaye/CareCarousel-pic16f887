;==============================================================================
; vending_pic_as.asm - PIC16F887 carousel vending machine (ELE3614 portfolio)
;
; pic-as translation of vending.asm (MPASM syntax). Same program, same
; addresses. Built as below, it gives the same program words as the gpasm
; build of vending.asm (hex/vending_proteus.hex, hex/vending_membrane.hex),
; with one harmless exception: each banksel becomes the same two instructions
; (set/clear STATUS bits RP0 and RP1), but pic-as writes RP1 first and gpasm
; writes RP0 first. The bank selected afterwards is identical.
;
; Assembler : pic-as (comes with MPLAB XC8; tested with XC8 v4.00 and
;             PIC16Fxxx_DFP 1.8.167)
; Clock     : internal 8 MHz  ->  Fcy = 2 MHz, 0.5 us per instruction
;
; Build (one command, written on three lines here):
;   pic-as -mcpu=16F887 -xassembler-with-cpp
;          -mdfp="C:/Program Files/Microchip/MPLABX/v6.35/packs/Microchip/PIC16Fxxx_DFP/1.8.167/xc8"
;          src/vending_pic_as.asm -o build/vending_proteus.hex
;   Add -DPROTEUS_KEYPAD=0 for the real 4x4 membrane keypad.
;   -mdfp            : the device pack (chip definitions) that MPLAB X installed
;   -xassembler-with-cpp : run the preprocessor (#include, #define, #if) even
;                      though the file ends in .asm; without it they are skipped
;
; What changed from the MPASM version
;   list / errorlevel     -> PROCESSOR (the chip is also given by -mcpu)
;   #include <p16f887.inc> -> #include <xc.inc>
;   __CONFIG word, a & b  -> one CONFIG name = value line per setting
;   cblock 0x20 / 0x70    -> PSECT udata_bank0 / udata_shr, one DS 1 per variable
;   org                   -> one absolute code PSECT, then ORG exactly as before
;   REG,BITNAME           -> REG, REG_BITNAME_POSN  (in xc.inc a bare bit name
;                            such as INTF already contains its register)
;   b'01010101'           -> 01010101B
;   goto $-2              -> goto a named label
;   dt "ABC", 0           -> one retlw per character
;   end                   -> END reset_vec
;
; What it does
;   - Homes the carousel at power-up (turns until the home sensor reads 0)
;   - Coin button on RB0 (external interrupt) adds 1 credit, max 9
;   - Keys 1-8 rotate the carousel to that slot and vend it (1 credit each)
;   - Timer2 interrupt every 2 ms takes one half-step (non-blocking)
;   - LM35 on AN0 is read every second; temperature shown on the LCD
;   - USART 9600 baud logs coins, sales, refunds and temperature to a PC
;   - 10 s with credit but no selection -> timeout and refund
;
; Pin map
;   RB0/INT  coin button to GND (weak pull-up, falling-edge interrupt)
;   RB1-RB4  keypad columns C1-C4 (inputs, weak pull-ups)
;   RB5      home sensor, 0 = carousel at home
;   RD0-RD3  keypad rows R1-R4 (scanned by switching TRISD)
;   RD4-RD7  LCD D4-D7 (4-bit mode)
;   RE0/RE1  LCD RS / E (LCD RW tied to GND)
;   RC0-RC3  ULN2003 IN1-IN4 (written only by the Timer2 ISR)
;   RC6/RC7  USART TX / RX
;   RA0/AN0  LM35 output
;   RA1/RA2  green / red LED
;==============================================================================
        PROCESSOR 16F887
; xc.inc: register names, bit positions and CONFIG names for the chip given by
; -mcpu. (No comment after #include itself: the preprocessor reads that line and
; does not know ';' comments.)
        #include <xc.inc>

; Configuration bits (MPASM: two __CONFIG lines of _NAME_VALUE flags ANDed)
; CONFIG1
        CONFIG  FOSC = INTRC_NOCLKOUT   ; internal oscillator, RA6/RA7 are I/O
        CONFIG  WDTE = OFF              ; watchdog timer off
        CONFIG  PWRTE = ON              ; power-up timer on
        CONFIG  MCLRE = ON              ; RE3/MCLR is the reset pin
        CONFIG  CP = OFF                ; program memory not code-protected
        CONFIG  CPD = OFF               ; data EEPROM not code-protected
        CONFIG  BOREN = OFF             ; brown-out reset off
        CONFIG  IESO = OFF              ; internal/external switchover off
        CONFIG  FCMEN = OFF             ; fail-safe clock monitor off
        CONFIG  LVP = OFF               ; RB3 is normal I/O (high-voltage programming)
        CONFIG  DEBUG = OFF             ; in-circuit debugger off
; CONFIG2
        CONFIG  BOR4V = BOR40V          ; brown-out level 4.0 V (unused: BOREN = OFF)
        CONFIG  WRT = OFF               ; flash self-write protection off

; 1 = Proteus KEYPAD-SMALLCALC labels (7 8 9 / on the top row)
; 0 = 4x4 membrane keypad (1 2 3 A on the top row) for the real build
#ifndef PROTEUS_KEYPAD
#define PROTEUS_KEYPAD 1
#endif

;------------------------------------------------------------------------------
; Constants
;------------------------------------------------------------------------------
N_SLOTS         equ     8
MAX_CREDIT      equ     9
HOME_STEPS_HI   equ     0x10            ; 0x1000 = 4096 half-steps = one full turn
COIN_REARM      equ     25              ; 25 x 2 ms = 50 ms released before next coin

; state machine
S_HOME          equ     0
S_IDLE          equ     1
S_VEND          equ     2
S_MSG           equ     3

; bits in flags
F_10MS          equ     0               ; ISR: 10 ms have passed
F_COIN          equ     1               ; ISR: a coin was accepted
F_COILS         equ     2               ; ISR: coils are energised
F_DONE          equ     3               ; ISR: move finished
F_HOMING        equ     4               ; main: stop at the home sensor
F_HOMEOK        equ     5               ; ISR: home sensor found
F_REDRAW        equ     6               ; main: redraw the idle screen

;------------------------------------------------------------------------------
; RAM
;------------------------------------------------------------------------------
        PSECT   udata_bank0             ; bank 0 RAM 0x20-0x6F (was cblock 0x20);
                                        ; the linker places it at 0x20, as before
flags:          DS      1
; half-steps still to take
steps_lo:       DS      1
steps_hi:       DS      1
phase:          DS      1               ; half-step table index 0-7
div5:           DS      1               ; 2 ms ticks -> 10 ms
coin_lock:      DS      1               ; coin re-arm countdown
credit:         DS      1
state:          DS      1
position:       DS      1               ; slot index now at the chute (0-7)
target:         DS      1
key:            DS      1               ; ASCII of the key being handled
kp_prev:        DS      1
kp_db:          DS      1
kp_row:         DS      1
kp_mask:        DS      1
kp_cols:        DS      1
kp_idx:         DS      1
; 10 ms countdowns
t_key:          DS      1
t_msg:          DS      1
t_100:          DS      1
; 100 ms countdowns
t_timeout:      DS      1
t_temp:         DS      1
t_log:          DS      1
temp_c:         DS      1
temp_old:       DS      1
ad_lo:          DS      1
ad_hi:          DS      1
ac_lo:          DS      1
ac_hi:          DS      1
bc_lo:          DS      1
bc_hi:          DS      1
d_hund:         DS      1
d_tens:         DS      1
d_ones:         DS      1
lcd_tmp:        DS      1
str_idx:        DS      1
str_cnt:        DS      1
dly1:           DS      1
dly2:           DS      1
dly3:           DS      1
num_tmp:        DS      1

        PSECT   udata_shr               ; common RAM 0x70-0x7F, same in every
                                        ; bank (was cblock 0x70)
w_save:         DS      1
status_save:    DS      1
pclath_save:    DS      1

GREEN_ON  macro
        bsf     PORTA,1
        endm
GREEN_OFF macro
        bcf     PORTA,1
        endm
RED_ON    macro
        bsf     PORTA,2
        endm
RED_OFF   macro
        bcf     PORTA,2
        endm

; offsets into the text tables (label minus table start minus 1)
#define T_TITLE     (L_TITLE    - LcdText - 1)
#define T_HOMING    (L_HOMING   - LcdText - 1)
#define T_INSERT    (L_INSERT   - LcdText - 1)
#define T_TEMP      (L_TEMP     - LcdText - 1)
#define T_CREDIT    (L_CREDIT   - LcdText - 1)
#define T_SELECT    (L_SELECT   - LcdText - 1)
#define T_VENDING   (L_VENDING  - LcdText - 1)
#define T_WAIT      (L_WAIT     - LcdText - 1)
#define T_TAKE      (L_TAKE     - LcdText - 1)
#define T_THANKS    (L_THANKS   - LcdText - 1)
#define T_INVALID   (L_INVALID  - LcdText - 1)
#define T_NOCREDIT  (L_NOCREDIT - LcdText - 1)
#define T_TRYAGAIN  (L_TRYAGAIN - LcdText - 1)
#define T_TIMEOUT   (L_TIMEOUT  - LcdText - 1)
#define T_REFUND    (L_REFUND   - LcdText - 1)
#define T_HOMEERR   (L_HOMEERR  - LcdText - 1)
#define T_CHECK     (L_CHECK    - LcdText - 1)

#define U_READY     (M_READY    - UartText - 1)
#define U_HOMEOK    (M_HOMEOK   - UartText - 1)
#define U_HOMEERR   (M_HOMEERR  - UartText - 1)
#define U_COIN      (M_COIN     - UartText - 1)
#define U_SOLD      (M_SOLD     - UartText - 1)
#define U_TEMPEQ    (M_TEMPEQ   - UartText - 1)
#define U_TEMP      (M_TEMP     - UartText - 1)
#define U_REFUND    (M_REFUND   - UartText - 1)

;==============================================================================
; All code and tables live in one absolute psect: 'abs' makes its addresses
; real program-memory addresses, so the ORG lines below work like MPASM's org.
; class=CODE puts it in program memory; delta=2 means each address holds one
; 14-bit instruction word (stored as 2 bytes).
        PSECT   vending_code, class=CODE, delta=2, abs
        ORG     0x0000
reset_vec:                              ; label added for END reset_vec
        goto    start

;==============================================================================
; Interrupt service routine (one vector at 0x0004)
;   INTF   : coin button          -> credit + 1
;   TMR2IF : every 2 ms           -> 10 ms flag, coin re-arm, one half-step
; Nothing in here waits, so the ISR always finishes in a few microseconds.
;==============================================================================
        ORG     0x0004
isr:
        movwf   w_save
        swapf   STATUS,W
        clrf    STATUS                  ; bank 0
        movwf   status_save
        movf    PCLATH,W
        movwf   pclath_save
        clrf    PCLATH

        ; ---- coin (RB0/INT, falling edge) ----
        btfss   INTCON, INTCON_INTF_POSN
        goto    isr_t2
        bcf     INTCON, INTCON_INTF_POSN
        movf    coin_lock,F             ; still bouncing / held?
        btfss   STATUS, STATUS_Z_POSN
        goto    isr_t2
        movlw   MAX_CREDIT
        subwf   credit,W                ; C = 0 when credit < MAX_CREDIT
        btfss   STATUS, STATUS_C_POSN
        incf    credit,F
        bsf     flags,F_COIN
        movlw   COIN_REARM
        movwf   coin_lock

isr_t2:
        btfss   PIR1, PIR1_TMR2IF_POSN
        goto    isr_exit
        bcf     PIR1, PIR1_TMR2IF_POSN

        ; ---- 10 ms time base for the main loop ----
        decfsz  div5,F
        goto    isr_coin_lock
        movlw   5
        movwf   div5
        bsf     flags,F_10MS

        ; ---- coin re-arms only after 50 ms with the button released ----
isr_coin_lock:
        movf    coin_lock,F
        btfsc   STATUS, STATUS_Z_POSN
        goto    isr_step
        btfss   PORTB,0                 ; button still pressed?
        goto    isr_relock
        decf    coin_lock,F
        goto    isr_step
isr_relock:
        movlw   COIN_REARM
        movwf   coin_lock

        ; ---- stepper: one half-step per tick while steps remain ----
isr_step:
        movf    steps_lo,W
        iorwf   steps_hi,W
        btfss   STATUS, STATUS_Z_POSN
        goto    isr_move
        btfss   flags,F_COILS           ; finished: release coils one tick
        goto    isr_exit                ; after the last step
        clrf    PORTC
        bcf     flags,F_COILS
        bsf     flags,F_DONE
        goto    isr_exit

isr_move:
        btfss   flags,F_HOMING
        goto    isr_do_step
        btfsc   PORTB,5                 ; home sensor low = at home
        goto    isr_do_step
        clrf    steps_lo                ; found home: stop here
        clrf    steps_hi
        bcf     flags,F_HOMING
        bsf     flags,F_HOMEOK
        bsf     flags,F_COILS           ; next tick releases coils, sets DONE
        goto    isr_exit

isr_do_step:
        incf    phase,F
        movlw   0x07
        andwf   phase,F                 ; phase = (phase + 1) AND 7
        movlw   HIGH HalfStep
        movwf   PCLATH
        movf    phase,W
        call    HalfStep
        movwf   PORTC                   ; RC0-RC3 = coil pattern
        bsf     flags,F_COILS
        movlw   1
        subwf   steps_lo,F              ; 16-bit decrement
        btfss   STATUS, STATUS_C_POSN
        decf    steps_hi,F

isr_exit:
        movf    pclath_save,W
        movwf   PCLATH
        swapf   status_save,W
        movwf   STATUS
        swapf   w_save,F
        swapf   w_save,W
        retfie

;==============================================================================
; Start-up
;==============================================================================
start:
        banksel OSCCON
        movlw   01110001B               ; IRCF = 111 (8 MHz), SCS = 1 (internal)
        movwf   OSCCON

        banksel ANSEL
        movlw   00000001B               ; only AN0 analog
        movwf   ANSEL
        clrf    ANSELH                  ; RB0-RB5 digital

        banksel PORTA
        clrf    PORTA
        clrf    PORTB
        clrf    PORTC
        clrf    PORTD                   ; row latches stay 0 for scanning
        clrf    PORTE

        banksel TRISA
        movlw   00000001B               ; RA0 in (LM35), RA1/RA2 LEDs out
        movwf   TRISA
        movlw   11111111B               ; PORTB all inputs
        movwf   TRISB
        movlw   10000000B               ; RC7 = RX in, RC0-RC3 stepper, RC6 = TX
        movwf   TRISC
        movlw   00001111B               ; rows idle as inputs, RD4-RD7 LCD out
        movwf   TRISD
        clrf    TRISE                   ; RE0 = RS, RE1 = E
        movlw   11111111B
        movwf   WPUB                    ; pull-ups available on all of PORTB
        movlw   00001000B               ; RBPU = 0 (pull-ups on), INTEDG = 0
        movwf   OPTION_REG              ; (falling edge), PSA = 1

        ; ADC: right justified, Vref = VDD/VSS, Fosc/32 (TAD = 4 us), AN0
        movlw   10000000B
        movwf   ADCON1
        banksel ADCON0
        movlw   10000001B
        movwf   ADCON0

        ; USART: 9600 baud = 8 MHz / (16 x (51 + 1)) = 9615 baud (+0.16 %)
        banksel SPBRG
        movlw   51
        movwf   SPBRG
        clrf    SPBRGH
        movlw   00100100B               ; TXEN = 1, BRGH = 1, async
        movwf   TXSTA
        banksel BAUDCTL
        clrf    BAUDCTL                 ; BRG16 = 0
        banksel RCSTA
        movlw   10010000B               ; SPEN = 1, CREN = 1
        movwf   RCSTA

        ; Timer2: 2 ms = (PR2 + 1) x 16 x 0.5 us with PR2 = 249, prescale 1:16
        banksel PR2
        movlw   249
        movwf   PR2
        banksel T2CON
        movlw   00000110B               ; postscale 1:1, TMR2ON, prescale 1:16
        movwf   T2CON

        ; clear 0x20-0x6F
        movlw   0x20
        movwf   FSR
clr_loop:
        clrf    INDF
        incf    FSR,F
        movlw   0x70
        subwf   FSR,W
        btfss   STATUS, STATUS_Z_POSN
        goto    clr_loop

        movlw   5
        movwf   div5
        movlw   10
        movwf   t_100
        movlw   0xFF
        movwf   kp_prev

        ; interrupts: Timer2 (peripheral) + RB0/INT
        banksel PIE1
        bsf     PIE1, PIE1_TMR2IE_POSN
        banksel PIR1
        bcf     PIR1, PIR1_TMR2IF_POSN
        movlw   11010000B               ; GIE, PEIE, INTE
        movwf   INTCON

        call    lcd_init
        movlw   T_TITLE
        call    lcd_line1
        movlw   T_HOMING
        call    lcd_line2
        movlw   U_READY
        call    uart_str

        call    read_temp
        movf    temp_c,W
        movwf   temp_old
        movlw   10
        movwf   t_temp                  ; read again in 1 s
        movlw   100
        movwf   t_log                   ; log temperature every 10 s

        call    start_homing
        movlw   S_HOME
        movwf   state

;==============================================================================
; Main loop: timers, periodic jobs, then one step of the state machine
;==============================================================================
main_loop:
        btfss   flags,F_10MS
        goto    ml_jobs
        bcf     flags,F_10MS
        call    tick_10ms

ml_jobs:
        movf    t_temp,F                ; every 1 s: read the LM35
        btfss   STATUS, STATUS_Z_POSN
        goto    ml_log
        movlw   10
        movwf   t_temp
        call    read_temp
        movf    temp_c,W
        xorwf   temp_old,W
        btfsc   STATUS, STATUS_Z_POSN
        goto    ml_log
        movf    temp_c,W
        movwf   temp_old
        bsf     flags,F_REDRAW
ml_log:
        movf    t_log,F                 ; every 10 s: log the temperature
        btfss   STATUS, STATUS_Z_POSN
        goto    ml_coin
        movlw   100
        movwf   t_log
        call    log_temp
ml_coin:
        btfsc   flags,F_COIN
        call    on_coin

        movf    state,W
        xorlw   S_HOME
        btfsc   STATUS, STATUS_Z_POSN
        goto    st_home
        movf    state,W
        xorlw   S_IDLE
        btfsc   STATUS, STATUS_Z_POSN
        goto    st_idle
        movf    state,W
        xorlw   S_VEND
        btfsc   STATUS, STATUS_Z_POSN
        goto    st_vend
        goto    st_msg

;------------------------------------------------------------------------------
; S_HOME: wait for the homing move to end
;------------------------------------------------------------------------------
st_home:
        btfss   flags,F_DONE
        goto    main_loop
        bcf     flags,F_DONE
        bcf     flags,F_HOMING
        clrf    position
        btfss   flags,F_HOMEOK
        goto    home_error
        movlw   U_HOMEOK
        call    uart_str
        bsf     flags,F_REDRAW
        movlw   S_IDLE
        movwf   state
        goto    main_loop
home_error:
        movlw   U_HOMEERR
        call    uart_str
        RED_ON
        movlw   T_HOMEERR
        call    lcd_line1
        movlw   T_CHECK
        call    lcd_line2
        movlw   200                     ; 2 s
        movwf   t_msg
        movlw   S_MSG
        movwf   state
        goto    main_loop

;------------------------------------------------------------------------------
; S_IDLE: show credit / temperature, read keys, handle the timeout
;------------------------------------------------------------------------------
st_idle:
        btfss   flags,F_REDRAW
        goto    idle_timeout
        bcf     flags,F_REDRAW
        call    draw_idle
idle_timeout:
        movf    credit,F                ; timeout only matters with credit
        btfsc   STATUS, STATUS_Z_POSN
        goto    idle_keys
        movf    t_timeout,F
        btfsc   STATUS, STATUS_Z_POSN
        goto    do_timeout
idle_keys:
        call    get_key                 ; W = ASCII key, 0 = none
        movwf   key
        movf    key,F
        btfsc   STATUS, STATUS_Z_POSN
        goto    main_loop
        movlw   '1'
        subwf   key,W                   ; W = key - '1'
        movwf   target
        movlw   N_SLOTS
        subwf   target,W                ; C = 1 when target >= 8 (not 1-8)
        btfsc   STATUS, STATUS_C_POSN
        goto    bad_key
        movf    credit,F
        btfsc   STATUS, STATUS_Z_POSN
        goto    no_credit
        goto    start_vend

bad_key:
        movlw   T_INVALID
        goto    show_error
no_credit:
        movlw   T_NOCREDIT
show_error:
        call    lcd_line1
        movlw   T_TRYAGAIN
        call    lcd_line2
        RED_ON
        movlw   150                     ; 1.5 s
        movwf   t_msg
        movlw   S_MSG
        movwf   state
        goto    main_loop

do_timeout:
        movlw   U_REFUND
        call    uart_str
        movf    credit,W
        call    uart_digit
        call    uart_crlf
        clrf    credit
        GREEN_OFF
        RED_ON
        movlw   T_TIMEOUT
        call    lcd_line1
        movlw   T_REFUND
        call    lcd_line2
        movlw   200
        movwf   t_msg
        movlw   S_MSG
        movwf   state
        goto    main_loop

; slots to turn = (target - position) AND 7, half-steps = slots x 512
start_vend:
        GREEN_ON
        movlw   T_VENDING
        call    lcd_line1
        movlw   0x8D                    ; line 1, column 13
        call    lcd_cmd
        movf    key,W
        call    lcd_data
        movlw   T_WAIT
        call    lcd_line2
        bcf     flags,F_DONE
        movf    position,W
        subwf   target,W
        andlw   0x07
        movwf   num_tmp
        btfsc   STATUS, STATUS_Z_POSN
        goto    sv_here                 ; slot is already at the chute
        bcf     STATUS, STATUS_C_POSN
        rlf     num_tmp,W               ; x 512 -> high byte = slots x 2
        call    set_steps
        goto    sv_state
sv_here:
        bsf     flags,F_DONE
sv_state:
        movlw   S_VEND
        movwf   state
        goto    main_loop

;------------------------------------------------------------------------------
; S_VEND: wait for the carousel, then charge, log and thank
;------------------------------------------------------------------------------
st_vend:
        btfss   flags,F_DONE
        goto    main_loop
        bcf     flags,F_DONE
        movf    target,W
        movwf   position
        movf    credit,F
        btfss   STATUS, STATUS_Z_POSN
        decf    credit,F
        movlw   U_SOLD
        call    uart_str
        movf    key,W
        call    uart_tx
        movlw   U_TEMPEQ
        call    uart_str
        movf    temp_c,W
        call    uart_number
        movlw   'C'
        call    uart_tx
        call    uart_crlf
        movlw   T_TAKE
        call    lcd_line1
        movlw   T_THANKS
        call    lcd_line2
        movlw   200                     ; 2 s
        movwf   t_msg
        movlw   100                     ; fresh 10 s if credit is left
        movwf   t_timeout
        movlw   S_MSG
        movwf   state
        goto    main_loop

;------------------------------------------------------------------------------
; S_MSG: hold a message on the LCD, then back to idle
;------------------------------------------------------------------------------
st_msg:
        movf    t_msg,F
        btfss   STATUS, STATUS_Z_POSN
        goto    main_loop
        GREEN_OFF
        RED_OFF
        bsf     flags,F_REDRAW
        movlw   S_IDLE
        movwf   state
        goto    main_loop

;==============================================================================
; Helpers
;==============================================================================
; 10 ms tick: count down the software timers
tick_10ms:
        movf    t_key,F
        btfss   STATUS, STATUS_Z_POSN
        decf    t_key,F
        movf    t_msg,F
        btfss   STATUS, STATUS_Z_POSN
        decf    t_msg,F
        decfsz  t_100,F
        return
        movlw   10
        movwf   t_100
        movf    t_timeout,F
        btfss   STATUS, STATUS_Z_POSN
        decf    t_timeout,F
        movf    t_temp,F
        btfss   STATUS, STATUS_Z_POSN
        decf    t_temp,F
        movf    t_log,F
        btfss   STATUS, STATUS_Z_POSN
        decf    t_log,F
        return

on_coin:
        bcf     flags,F_COIN
        movlw   100                     ; 10 s to choose
        movwf   t_timeout
        bsf     flags,F_REDRAW
        movlw   U_COIN
        call    uart_str
        movf    credit,W
        call    uart_digit
        goto    uart_crlf

draw_idle:
        movf    credit,F
        btfss   STATUS, STATUS_Z_POSN
        goto    di_credit
        GREEN_OFF
        movlw   T_INSERT
        call    lcd_line1
        movlw   T_TEMP
        call    lcd_line2
        movlw   0xC6                    ; line 2, column 6
        call    lcd_cmd
        movf    temp_c,W
        call    lcd_number
        movlw   'C'
        goto    lcd_data
di_credit:
        GREEN_ON                        ; ready to select
        movlw   T_CREDIT
        call    lcd_line1
        movlw   0x88                    ; line 1, column 8
        call    lcd_cmd
        movf    credit,W
        addlw   '0'
        call    lcd_data
        movlw   T_SELECT
        goto    lcd_line2

; homing: up to one full turn, stopping early at the home sensor
start_homing:
sh_gie_off:
        bcf     INTCON, INTCON_GIE_POSN
        btfsc   INTCON, INTCON_GIE_POSN
        goto    sh_gie_off              ; (was goto $-2) until GIE reads 0
        clrf    steps_lo
        movlw   HOME_STEPS_HI
        movwf   steps_hi
        bcf     flags,F_DONE
        bcf     flags,F_HOMEOK
        bsf     flags,F_HOMING
        bsf     INTCON, INTCON_GIE_POSN
        return

; W = high byte of the half-step count (low byte 0); ISR paused while writing
set_steps:
        movwf   num_tmp
ss_gie_off:
        bcf     INTCON, INTCON_GIE_POSN
        btfsc   INTCON, INTCON_GIE_POSN
        goto    ss_gie_off              ; (was goto $-2) until GIE reads 0
        clrf    steps_lo
        movf    num_tmp,W
        movwf   steps_hi
        bsf     INTCON, INTCON_GIE_POSN
        return

;------------------------------------------------------------------------------
; Keypad: scan every 20 ms, report a key once after two equal scans
;------------------------------------------------------------------------------
get_key:
        movf    t_key,F
        btfss   STATUS, STATUS_Z_POSN
        retlw   0
        movlw   2
        movwf   t_key
        call    kp_scan                 ; W = row x 4 + column, or 0xFF
        movwf   kp_idx
        xorwf   kp_prev,W
        btfsc   STATUS, STATUS_Z_POSN
        goto    gk_same
        movf    kp_idx,W                ; changed: start debouncing again
        movwf   kp_prev
        clrf    kp_db
        retlw   0
gk_same:
        movf    kp_db,F
        btfss   STATUS, STATUS_Z_POSN
        retlw   0                       ; already reported this press
        incf    kp_db,F
        movf    kp_idx,W
        xorlw   0xFF
        btfsc   STATUS, STATUS_Z_POSN
        retlw   0                       ; stable, but no key down
        movlw   HIGH KeyMap
        movwf   PCLATH
        movf    kp_idx,W
        goto    KeyMap                  ; returns ASCII to get_key's caller

; Only the active row is an output (driving 0); idle rows float, so two
; pressed keys can never short two outputs together.
kp_scan:
        clrf    kp_row
        movlw   00001110B
        movwf   kp_mask
ks_loop:
        movf    kp_mask,W
        banksel TRISD
        movwf   TRISD
        banksel PORTB
        call    delay_10us
        comf    PORTB,W                 ; pressed column reads 0 -> 1
        andlw   00011110B               ; RB1-RB4
        movwf   kp_cols
        btfss   STATUS, STATUS_Z_POSN
        goto    ks_hit
        incf    kp_row,F
        bsf     STATUS, STATUS_C_POSN
        rlf     kp_mask,F               ; 1110 -> 1101 -> 1011 -> 0111
        movlw   0x0F
        andwf   kp_mask,F
        movf    kp_row,W
        xorlw   4
        btfss   STATUS, STATUS_Z_POSN
        goto    ks_loop
        call    ks_idle
        retlw   0xFF
ks_hit:
        call    ks_idle
        movlw   0
        btfsc   kp_cols,1
        goto    ks_col
        movlw   1
        btfsc   kp_cols,2
        goto    ks_col
        movlw   2
        btfsc   kp_cols,3
        goto    ks_col
        movlw   3
ks_col:
        movwf   kp_cols                 ; column 0-3
        bcf     STATUS, STATUS_C_POSN
        rlf     kp_row,F
        rlf     kp_row,W                ; W = row x 4
        addwf   kp_cols,W
        return
ks_idle:
        banksel TRISD
        movlw   00001111B
        movwf   TRISD
        banksel PORTB
        return

;------------------------------------------------------------------------------
; LM35 on AN0: temp_c = (ADC x 125 + 128) / 256
; 5 V / 1023 per step and 10 mV per degC give 0.489 degC per step, and
; 125/256 = 0.488. ADC x 125 is built as ADC x 128 - ADC x 2 - ADC.
;------------------------------------------------------------------------------
read_temp:
        banksel ADCON0
        bsf     ADCON0, ADCON0_GO_POSN
rt_wait:
        btfsc   ADCON0, ADCON0_GO_POSN
        goto    rt_wait
        movf    ADRESH,W
        movwf   ad_hi
        banksel ADRESL
        movf    ADRESL,W
        banksel PORTA
        movwf   ad_lo
        movlw   0xFE                    ; above 2.5 V is not a real LM35
        andwf   ad_hi,W                 ; reading: clamp it
        btfsc   STATUS, STATUS_Z_POSN
        goto    rt_calc
        movlw   249
        movwf   temp_c
        return
rt_calc:
        movf    ad_lo,W                 ; ac = ADC << 7
        movwf   ac_lo
        movf    ad_hi,W
        movwf   ac_hi
        movlw   7
        movwf   num_tmp
rt_shift:
        bcf     STATUS, STATUS_C_POSN
        rlf     ac_lo,F
        rlf     ac_hi,F
        decfsz  num_tmp,F
        goto    rt_shift
        bcf     STATUS, STATUS_C_POSN   ; bc = ADC << 1
        rlf     ad_lo,W
        movwf   bc_lo
        rlf     ad_hi,W
        movwf   bc_hi
        movf    bc_lo,W                 ; ac = ac - bc
        subwf   ac_lo,F
        btfss   STATUS, STATUS_C_POSN
        decf    ac_hi,F
        movf    bc_hi,W
        subwf   ac_hi,F
        movf    ad_lo,W                 ; ac = ac - ADC
        subwf   ac_lo,F
        btfss   STATUS, STATUS_C_POSN
        decf    ac_hi,F
        movf    ad_hi,W
        subwf   ac_hi,F
        movlw   0x80                    ; round
        addwf   ac_lo,F
        btfsc   STATUS, STATUS_C_POSN
        incf    ac_hi,F
        movf    ac_hi,W                 ; >> 8
        movwf   temp_c
        return

log_temp:
        movlw   U_TEMP
        call    uart_str
        movf    temp_c,W
        call    uart_number
        movlw   'C'
        call    uart_tx
        goto    uart_crlf

;------------------------------------------------------------------------------
; W (0-255) -> d_hund, d_tens, d_ones by repeated subtraction
;------------------------------------------------------------------------------
bin2dec:
        movwf   d_ones
        clrf    d_hund
        clrf    d_tens
bd_hund:
        movlw   100
        subwf   d_ones,W
        btfss   STATUS, STATUS_C_POSN
        goto    bd_tens
        movwf   d_ones
        incf    d_hund,F
        goto    bd_hund
bd_tens:
        movlw   10
        subwf   d_ones,W
        btfss   STATUS, STATUS_C_POSN
        return
        movwf   d_ones
        incf    d_tens,F
        goto    bd_tens

lcd_number:                             ; W -> LCD, no leading zeros
        call    bin2dec
        movf    d_hund,W
        btfsc   STATUS, STATUS_Z_POSN
        goto    ln_tens
        addlw   '0'
        call    lcd_data
        movf    d_tens,W
        goto    ln_tens_out
ln_tens:
        movf    d_tens,W
        btfsc   STATUS, STATUS_Z_POSN
        goto    ln_ones
ln_tens_out:
        addlw   '0'
        call    lcd_data
ln_ones:
        movf    d_ones,W
        addlw   '0'
        goto    lcd_data

uart_number:                            ; W -> USART, no leading zeros
        call    bin2dec
        movf    d_hund,W
        btfsc   STATUS, STATUS_Z_POSN
        goto    un_tens
        addlw   '0'
        call    uart_tx
        movf    d_tens,W
        goto    un_tens_out
un_tens:
        movf    d_tens,W
        btfsc   STATUS, STATUS_Z_POSN
        goto    un_ones
un_tens_out:
        addlw   '0'
        call    uart_tx
un_ones:
        movf    d_ones,W
        addlw   '0'
        goto    uart_tx

;------------------------------------------------------------------------------
; USART
;------------------------------------------------------------------------------
uart_tx:                                ; send W
        btfss   PIR1, PIR1_TXIF_POSN    ; wait for a free TXREG
        goto    uart_tx
        movwf   TXREG
        return

uart_digit:                             ; send W (0-9) as a digit
        addlw   '0'
        goto    uart_tx

uart_crlf:
        movlw   0x0D
        call    uart_tx
        movlw   0x0A
        goto    uart_tx

uart_str:                               ; W = offset in UartText
        movwf   str_idx
us_loop:
        movlw   HIGH UartText
        movwf   PCLATH
        movf    str_idx,W
        call    UartText
        iorlw   0
        btfsc   STATUS, STATUS_Z_POSN
        return
        call    uart_tx
        incf    str_idx,F
        goto    us_loop

;------------------------------------------------------------------------------
; LCD (HD44780, 4-bit, RW = GND, so fixed delays instead of the busy flag)
;------------------------------------------------------------------------------
lcd_init:
        movlw   50
        call    delay_ms                ; power-up
        bcf     PORTE,0                 ; RS = 0
        movlw   0x30
        call    lcd_nibble
        movlw   5
        call    delay_ms
        movlw   0x30
        call    lcd_nibble
        call    delay_100us
        movlw   0x30
        call    lcd_nibble
        call    delay_100us
        movlw   0x20                    ; now in 4-bit mode
        call    lcd_nibble
        call    delay_100us
        movlw   0x28                    ; 4-bit, 2 lines, 5x8 font
        call    lcd_cmd
        movlw   0x0C                    ; display on, cursor off
        call    lcd_cmd
        movlw   0x06                    ; cursor moves right
        call    lcd_cmd
        movlw   0x01                    ; clear
        call    lcd_cmd
        movlw   2
        goto    delay_ms

lcd_nibble:                             ; W<7:4> -> D7-D4, pulse E
        andlw   0xF0                    ; keeps the row latches RD0-RD3 at 0
        movwf   PORTD
        bsf     PORTE,1
        nop
        nop
        bcf     PORTE,1
        return

lcd_cmd:
        bcf     PORTE,0                 ; RS = 0: command
        goto    lcd_byte
lcd_data:
        bsf     PORTE,0                 ; RS = 1: character
lcd_byte:
        movwf   lcd_tmp
        call    lcd_nibble              ; high nibble
        swapf   lcd_tmp,W
        call    lcd_nibble              ; low nibble
        goto    delay_50us

lcd_line1:                              ; W = offset in LcdText
        movwf   str_idx
        movlw   0x80
        goto    lcd_line
lcd_line2:
        movwf   str_idx
        movlw   0xC0
lcd_line:                               ; print, then pad to 16 characters
        call    lcd_cmd
        movlw   16
        movwf   str_cnt
ll_loop:
        movlw   HIGH LcdText
        movwf   PCLATH
        movf    str_idx,W
        call    LcdText
        iorlw   0
        btfsc   STATUS, STATUS_Z_POSN
        goto    ll_pad
        call    lcd_data
        incf    str_idx,F
        decfsz  str_cnt,F
        goto    ll_loop
        return
ll_pad:
        movlw   ' '
        call    lcd_data
        decfsz  str_cnt,F
        goto    ll_pad
        return

;------------------------------------------------------------------------------
; Delays at Fcy = 2 MHz (0.5 us per cycle), call and return included
;------------------------------------------------------------------------------
delay_10us:                             ; 22 cycles
        movlw   5
        goto    dly_us
delay_50us:                             ; 100 cycles
        movlw   31
        goto    dly_us
delay_100us:                            ; 202 cycles
        movlw   65
dly_us:
        movwf   dly1
du_loop:
        decfsz  dly1,F
        goto    du_loop
        return

delay_ms:                               ; W = milliseconds (1-255)
        movwf   dly3
dm_loop:
        movlw   10
        movwf   dly2
dm_inner:
        call    delay_100us
        decfsz  dly2,F
        goto    dm_inner
        decfsz  dly3,F
        goto    dm_loop
        return

;==============================================================================
; Tables (each stays inside one 256-word block for the PCL computed jump)
;==============================================================================
; pic-as has no dt directive, so each MPASM dt string is written out as one
; retlw per character; the comment above each block shows the original dt.
        ORG     0x0500
HalfStep:                               ; RC3..RC0 = IN4..IN1
        addwf   PCL,F
        retlw   00000001B               ; IN1
        retlw   00000011B               ; IN1 + IN2
        retlw   00000010B               ; IN2
        retlw   00000110B               ; IN2 + IN3
        retlw   00000100B               ; IN3
        retlw   00001100B               ; IN3 + IN4
        retlw   00001000B               ; IN4
        retlw   00001001B               ; IN4 + IN1

KeyMap:                                 ; index = row x 4 + column
        addwf   PCL,F
#if PROTEUS_KEYPAD == 1
        ; "789/"   Proteus KEYPAD-SMALLCALC
        retlw   '7'
        retlw   '8'
        retlw   '9'
        retlw   '/'
        ; "456*"
        retlw   '4'
        retlw   '5'
        retlw   '6'
        retlw   '*'
        ; "123-"
        retlw   '1'
        retlw   '2'
        retlw   '3'
        retlw   '-'
        ; "C0=+"
        retlw   'C'
        retlw   '0'
        retlw   '='
        retlw   '+'
#else
        ; "123A"   4x4 membrane keypad
        retlw   '1'
        retlw   '2'
        retlw   '3'
        retlw   'A'
        ; "456B"
        retlw   '4'
        retlw   '5'
        retlw   '6'
        retlw   'B'
        ; "789C"
        retlw   '7'
        retlw   '8'
        retlw   '9'
        retlw   'C'
        ; "*0#D"
        retlw   '*'
        retlw   '0'
        retlw   '#'
        retlw   'D'
#endif

        ORG     0x0600
UartText:
        addwf   PCL,F
M_READY:                                ; "VENDING MACHINE READY", 0x0D, 0x0A, 0
        retlw   'V'
        retlw   'E'
        retlw   'N'
        retlw   'D'
        retlw   'I'
        retlw   'N'
        retlw   'G'
        retlw   ' '
        retlw   'M'
        retlw   'A'
        retlw   'C'
        retlw   'H'
        retlw   'I'
        retlw   'N'
        retlw   'E'
        retlw   ' '
        retlw   'R'
        retlw   'E'
        retlw   'A'
        retlw   'D'
        retlw   'Y'
        retlw   0x0D
        retlw   0x0A
        retlw   0
M_HOMEOK:                               ; "HOME FOUND", 0x0D, 0x0A, 0
        retlw   'H'
        retlw   'O'
        retlw   'M'
        retlw   'E'
        retlw   ' '
        retlw   'F'
        retlw   'O'
        retlw   'U'
        retlw   'N'
        retlw   'D'
        retlw   0x0D
        retlw   0x0A
        retlw   0
M_HOMEERR:                              ; "HOME SENSOR NOT FOUND", 0x0D, 0x0A, 0
        retlw   'H'
        retlw   'O'
        retlw   'M'
        retlw   'E'
        retlw   ' '
        retlw   'S'
        retlw   'E'
        retlw   'N'
        retlw   'S'
        retlw   'O'
        retlw   'R'
        retlw   ' '
        retlw   'N'
        retlw   'O'
        retlw   'T'
        retlw   ' '
        retlw   'F'
        retlw   'O'
        retlw   'U'
        retlw   'N'
        retlw   'D'
        retlw   0x0D
        retlw   0x0A
        retlw   0
M_COIN:                                 ; "COIN, CREDIT=", 0
        retlw   'C'
        retlw   'O'
        retlw   'I'
        retlw   'N'
        retlw   ','
        retlw   ' '
        retlw   'C'
        retlw   'R'
        retlw   'E'
        retlw   'D'
        retlw   'I'
        retlw   'T'
        retlw   '='
        retlw   0
M_SOLD:                                 ; "SOLD ITEM ", 0
        retlw   'S'
        retlw   'O'
        retlw   'L'
        retlw   'D'
        retlw   ' '
        retlw   'I'
        retlw   'T'
        retlw   'E'
        retlw   'M'
        retlw   ' '
        retlw   0
M_TEMPEQ:                               ; ", TEMP=", 0
        retlw   ','
        retlw   ' '
        retlw   'T'
        retlw   'E'
        retlw   'M'
        retlw   'P'
        retlw   '='
        retlw   0
M_TEMP:                                 ; "TEMP=", 0
        retlw   'T'
        retlw   'E'
        retlw   'M'
        retlw   'P'
        retlw   '='
        retlw   0
M_REFUND:                               ; "TIMEOUT, REFUND ", 0
        retlw   'T'
        retlw   'I'
        retlw   'M'
        retlw   'E'
        retlw   'O'
        retlw   'U'
        retlw   'T'
        retlw   ','
        retlw   ' '
        retlw   'R'
        retlw   'E'
        retlw   'F'
        retlw   'U'
        retlw   'N'
        retlw   'D'
        retlw   ' '
        retlw   0

        ORG     0x0700
LcdText:
        addwf   PCL,F
L_TITLE:                                ; "VENDING MACHINE", 0
        retlw   'V'
        retlw   'E'
        retlw   'N'
        retlw   'D'
        retlw   'I'
        retlw   'N'
        retlw   'G'
        retlw   ' '
        retlw   'M'
        retlw   'A'
        retlw   'C'
        retlw   'H'
        retlw   'I'
        retlw   'N'
        retlw   'E'
        retlw   0
L_HOMING:                               ; "FINDING HOME...", 0
        retlw   'F'
        retlw   'I'
        retlw   'N'
        retlw   'D'
        retlw   'I'
        retlw   'N'
        retlw   'G'
        retlw   ' '
        retlw   'H'
        retlw   'O'
        retlw   'M'
        retlw   'E'
        retlw   '.'
        retlw   '.'
        retlw   '.'
        retlw   0
L_INSERT:                               ; "INSERT COIN", 0
        retlw   'I'
        retlw   'N'
        retlw   'S'
        retlw   'E'
        retlw   'R'
        retlw   'T'
        retlw   ' '
        retlw   'C'
        retlw   'O'
        retlw   'I'
        retlw   'N'
        retlw   0
L_TEMP:                                 ; "TEMP:", 0
        retlw   'T'
        retlw   'E'
        retlw   'M'
        retlw   'P'
        retlw   ':'
        retlw   0
L_CREDIT:                               ; "CREDIT:", 0
        retlw   'C'
        retlw   'R'
        retlw   'E'
        retlw   'D'
        retlw   'I'
        retlw   'T'
        retlw   ':'
        retlw   0
L_SELECT:                               ; "SELECT ITEM 1-8", 0
        retlw   'S'
        retlw   'E'
        retlw   'L'
        retlw   'E'
        retlw   'C'
        retlw   'T'
        retlw   ' '
        retlw   'I'
        retlw   'T'
        retlw   'E'
        retlw   'M'
        retlw   ' '
        retlw   '1'
        retlw   '-'
        retlw   '8'
        retlw   0
L_VENDING:                              ; "VENDING ITEM", 0
        retlw   'V'
        retlw   'E'
        retlw   'N'
        retlw   'D'
        retlw   'I'
        retlw   'N'
        retlw   'G'
        retlw   ' '
        retlw   'I'
        retlw   'T'
        retlw   'E'
        retlw   'M'
        retlw   0
L_WAIT:                                 ; "PLEASE WAIT...", 0
        retlw   'P'
        retlw   'L'
        retlw   'E'
        retlw   'A'
        retlw   'S'
        retlw   'E'
        retlw   ' '
        retlw   'W'
        retlw   'A'
        retlw   'I'
        retlw   'T'
        retlw   '.'
        retlw   '.'
        retlw   '.'
        retlw   0
L_TAKE:                                 ; "TAKE YOUR ITEM", 0
        retlw   'T'
        retlw   'A'
        retlw   'K'
        retlw   'E'
        retlw   ' '
        retlw   'Y'
        retlw   'O'
        retlw   'U'
        retlw   'R'
        retlw   ' '
        retlw   'I'
        retlw   'T'
        retlw   'E'
        retlw   'M'
        retlw   0
L_THANKS:                               ; "THANK YOU!", 0
        retlw   'T'
        retlw   'H'
        retlw   'A'
        retlw   'N'
        retlw   'K'
        retlw   ' '
        retlw   'Y'
        retlw   'O'
        retlw   'U'
        retlw   '!'
        retlw   0
L_INVALID:                              ; "INVALID KEY", 0
        retlw   'I'
        retlw   'N'
        retlw   'V'
        retlw   'A'
        retlw   'L'
        retlw   'I'
        retlw   'D'
        retlw   ' '
        retlw   'K'
        retlw   'E'
        retlw   'Y'
        retlw   0
L_NOCREDIT:                             ; "NO CREDIT", 0
        retlw   'N'
        retlw   'O'
        retlw   ' '
        retlw   'C'
        retlw   'R'
        retlw   'E'
        retlw   'D'
        retlw   'I'
        retlw   'T'
        retlw   0
L_TRYAGAIN:                             ; "TRY AGAIN", 0
        retlw   'T'
        retlw   'R'
        retlw   'Y'
        retlw   ' '
        retlw   'A'
        retlw   'G'
        retlw   'A'
        retlw   'I'
        retlw   'N'
        retlw   0
L_TIMEOUT:                              ; "TIME OUT", 0
        retlw   'T'
        retlw   'I'
        retlw   'M'
        retlw   'E'
        retlw   ' '
        retlw   'O'
        retlw   'U'
        retlw   'T'
        retlw   0
L_REFUND:                               ; "COINS RETURNED", 0
        retlw   'C'
        retlw   'O'
        retlw   'I'
        retlw   'N'
        retlw   'S'
        retlw   ' '
        retlw   'R'
        retlw   'E'
        retlw   'T'
        retlw   'U'
        retlw   'R'
        retlw   'N'
        retlw   'E'
        retlw   'D'
        retlw   0
L_HOMEERR:                              ; "HOME NOT FOUND", 0
        retlw   'H'
        retlw   'O'
        retlw   'M'
        retlw   'E'
        retlw   ' '
        retlw   'N'
        retlw   'O'
        retlw   'T'
        retlw   ' '
        retlw   'F'
        retlw   'O'
        retlw   'U'
        retlw   'N'
        retlw   'D'
        retlw   0
L_CHECK:                                ; "CHECK SENSOR", 0
        retlw   'C'
        retlw   'H'
        retlw   'E'
        retlw   'C'
        retlw   'K'
        retlw   ' '
        retlw   'S'
        retlw   'E'
        retlw   'N'
        retlw   'S'
        retlw   'O'
        retlw   'R'
        retlw   0

        END     reset_vec               ; execution starts at the reset vector
