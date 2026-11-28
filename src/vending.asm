;==============================================================================
; vending.asm - PIC16F887 carousel vending machine (ELE3614 portfolio)
;
; Assembler : MPASM syntax (MPLAB X 5.35 or older, or gpasm)
; Clock     : internal 8 MHz  ->  Fcy = 2 MHz, 0.5 us per instruction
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
        list    p=16f887, r=dec
        #include <p16f887.inc>
        errorlevel -302                 ; "not in bank 0" reminders

        __CONFIG _CONFIG1, _FOSC_INTRC_NOCLKOUT & _WDTE_OFF & _PWRTE_ON & _MCLRE_ON & _CP_OFF & _CPD_OFF & _BOREN_OFF & _IESO_OFF & _FCMEN_OFF & _LVP_OFF & _DEBUG_OFF
        __CONFIG _CONFIG2, _BOR40V & _WRT_OFF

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
        cblock  0x20
        flags
        steps_lo, steps_hi              ; half-steps still to take
        phase                           ; half-step table index 0-7
        div5                            ; 2 ms ticks -> 10 ms
        coin_lock                       ; coin re-arm countdown
        credit
        state
        position                        ; slot index now at the chute (0-7)
        target
        key                             ; ASCII of the key being handled
        kp_prev, kp_db, kp_row, kp_mask, kp_cols, kp_idx
        t_key, t_msg, t_100             ; 10 ms countdowns
        t_timeout, t_temp, t_log        ; 100 ms countdowns
        temp_c, temp_old
        ad_lo, ad_hi, ac_lo, ac_hi, bc_lo, bc_hi
        d_hund, d_tens, d_ones
        lcd_tmp, str_idx, str_cnt
        dly1, dly2, dly3
        num_tmp
        endc

        cblock  0x70                    ; common RAM, same in every bank
        w_save
        status_save
        pclath_save
        endc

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
        org     0x0000
        goto    start

;==============================================================================
; Interrupt service routine (one vector at 0x0004)
;   INTF   : coin button          -> credit + 1
;   TMR2IF : every 2 ms           -> 10 ms flag, coin re-arm, one half-step
; Nothing in here waits, so the ISR always finishes in a few microseconds.
;==============================================================================
        org     0x0004
isr:
        movwf   w_save
        swapf   STATUS,W
        clrf    STATUS                  ; bank 0
        movwf   status_save
        movf    PCLATH,W
        movwf   pclath_save
        clrf    PCLATH

        ; ---- coin (RB0/INT, falling edge) ----
        btfss   INTCON,INTF
        goto    isr_t2
        bcf     INTCON,INTF
        movf    coin_lock,F             ; still bouncing / held?
        btfss   STATUS,Z
        goto    isr_t2
        movlw   MAX_CREDIT
        subwf   credit,W                ; C = 0 when credit < MAX_CREDIT
        btfss   STATUS,C
        incf    credit,F
        bsf     flags,F_COIN
        movlw   COIN_REARM
        movwf   coin_lock

isr_t2:
        btfss   PIR1,TMR2IF
        goto    isr_exit
        bcf     PIR1,TMR2IF

        ; ---- 10 ms time base for the main loop ----
        decfsz  div5,F
        goto    isr_coin_lock
        movlw   5
        movwf   div5
        bsf     flags,F_10MS

        ; ---- coin re-arms only after 50 ms with the button released ----
isr_coin_lock:
        movf    coin_lock,F
        btfsc   STATUS,Z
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
        btfss   STATUS,Z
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
        btfss   STATUS,C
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
        movlw   b'01110001'             ; IRCF = 111 (8 MHz), SCS = 1 (internal)
        movwf   OSCCON

        banksel ANSEL
        movlw   b'00000001'             ; only AN0 analog
        movwf   ANSEL
        clrf    ANSELH                  ; RB0-RB5 digital

        banksel PORTA
        clrf    PORTA
        clrf    PORTB
        clrf    PORTC
        clrf    PORTD                   ; row latches stay 0 for scanning
        clrf    PORTE

        banksel TRISA
        movlw   b'00000001'             ; RA0 in (LM35), RA1/RA2 LEDs out
        movwf   TRISA
        movlw   b'11111111'             ; PORTB all inputs
        movwf   TRISB
        movlw   b'10000000'             ; RC7 = RX in, RC0-RC3 stepper, RC6 = TX
        movwf   TRISC
        movlw   b'00001111'             ; rows idle as inputs, RD4-RD7 LCD out
        movwf   TRISD
        clrf    TRISE                   ; RE0 = RS, RE1 = E
        movlw   b'11111111'
        movwf   WPUB                    ; pull-ups available on all of PORTB
        movlw   b'00001000'             ; RBPU = 0 (pull-ups on), INTEDG = 0
        movwf   OPTION_REG              ; (falling edge), PSA = 1

        ; ADC: right justified, Vref = VDD/VSS, Fosc/32 (TAD = 4 us), AN0
        movlw   b'10000000'
        movwf   ADCON1
        banksel ADCON0
        movlw   b'10000001'
        movwf   ADCON0

        ; USART: 9600 baud = 8 MHz / (16 x (51 + 1)) = 9615 baud (+0.16 %)
        banksel SPBRG
        movlw   51
        movwf   SPBRG
        clrf    SPBRGH
        movlw   b'00100100'             ; TXEN = 1, BRGH = 1, async
        movwf   TXSTA
        banksel BAUDCTL
        clrf    BAUDCTL                 ; BRG16 = 0
        banksel RCSTA
        movlw   b'10010000'             ; SPEN = 1, CREN = 1
        movwf   RCSTA

        ; Timer2: 2 ms = (PR2 + 1) x 16 x 0.5 us with PR2 = 249, prescale 1:16
        banksel PR2
        movlw   249
        movwf   PR2
        banksel T2CON
        movlw   b'00000110'             ; postscale 1:1, TMR2ON, prescale 1:16
        movwf   T2CON

        ; clear 0x20-0x6F
        movlw   0x20
        movwf   FSR
clr_loop:
        clrf    INDF
        incf    FSR,F
        movlw   0x70
        subwf   FSR,W
        btfss   STATUS,Z
        goto    clr_loop

        movlw   5
        movwf   div5
        movlw   10
        movwf   t_100
        movlw   0xFF
        movwf   kp_prev

        ; interrupts: Timer2 (peripheral) + RB0/INT
        banksel PIE1
        bsf     PIE1,TMR2IE
        banksel PIR1
        bcf     PIR1,TMR2IF
        movlw   b'11010000'             ; GIE, PEIE, INTE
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
        btfss   STATUS,Z
        goto    ml_log
        movlw   10
        movwf   t_temp
        call    read_temp
        movf    temp_c,W
        xorwf   temp_old,W
        btfsc   STATUS,Z
        goto    ml_log
        movf    temp_c,W
        movwf   temp_old
        bsf     flags,F_REDRAW
ml_log:
        movf    t_log,F                 ; every 10 s: log the temperature
        btfss   STATUS,Z
        goto    ml_coin
        movlw   100
        movwf   t_log
        call    log_temp
ml_coin:
        btfsc   flags,F_COIN
        call    on_coin

        movf    state,W
        xorlw   S_HOME
        btfsc   STATUS,Z
        goto    st_home
        movf    state,W
        xorlw   S_IDLE
        btfsc   STATUS,Z
        goto    st_idle
        movf    state,W
        xorlw   S_VEND
        btfsc   STATUS,Z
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
        btfsc   STATUS,Z
        goto    idle_keys
        movf    t_timeout,F
        btfsc   STATUS,Z
        goto    do_timeout
idle_keys:
        call    get_key                 ; W = ASCII key, 0 = none
        movwf   key
        movf    key,F
        btfsc   STATUS,Z
        goto    main_loop
        movlw   '1'
        subwf   key,W                   ; W = key - '1'
        movwf   target
        movlw   N_SLOTS
        subwf   target,W                ; C = 1 when target >= 8 (not 1-8)
        btfsc   STATUS,C
        goto    bad_key
        movf    credit,F
        btfsc   STATUS,Z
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
        btfsc   STATUS,Z
        goto    sv_here                 ; slot is already at the chute
        bcf     STATUS,C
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
        btfss   STATUS,Z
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
        btfss   STATUS,Z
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
        btfss   STATUS,Z
        decf    t_key,F
        movf    t_msg,F
        btfss   STATUS,Z
        decf    t_msg,F
        decfsz  t_100,F
        return
        movlw   10
        movwf   t_100
        movf    t_timeout,F
        btfss   STATUS,Z
        decf    t_timeout,F
        movf    t_temp,F
        btfss   STATUS,Z
        decf    t_temp,F
        movf    t_log,F
        btfss   STATUS,Z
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
        btfss   STATUS,Z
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
        bcf     INTCON,GIE
        btfsc   INTCON,GIE
        goto    $-2
        clrf    steps_lo
        movlw   HOME_STEPS_HI
        movwf   steps_hi
        bcf     flags,F_DONE
        bcf     flags,F_HOMEOK
        bsf     flags,F_HOMING
        bsf     INTCON,GIE
        return

; W = high byte of the half-step count (low byte 0); ISR paused while writing
set_steps:
        movwf   num_tmp
        bcf     INTCON,GIE
        btfsc   INTCON,GIE
        goto    $-2
        clrf    steps_lo
        movf    num_tmp,W
        movwf   steps_hi
        bsf     INTCON,GIE
        return

;------------------------------------------------------------------------------
; Keypad: scan every 20 ms, report a key once after two equal scans
;------------------------------------------------------------------------------
get_key:
        movf    t_key,F
        btfss   STATUS,Z
        retlw   0
        movlw   2
        movwf   t_key
        call    kp_scan                 ; W = row x 4 + column, or 0xFF
        movwf   kp_idx
        xorwf   kp_prev,W
        btfsc   STATUS,Z
        goto    gk_same
        movf    kp_idx,W                ; changed: start debouncing again
        movwf   kp_prev
        clrf    kp_db
        retlw   0
gk_same:
        movf    kp_db,F
        btfss   STATUS,Z
        retlw   0                       ; already reported this press
        incf    kp_db,F
        movf    kp_idx,W
        xorlw   0xFF
        btfsc   STATUS,Z
        retlw   0                       ; stable, but no key down
        movlw   HIGH KeyMap
        movwf   PCLATH
        movf    kp_idx,W
        goto    KeyMap                  ; returns ASCII to get_key's caller

; Only the active row is an output (driving 0); idle rows float, so two
; pressed keys can never short two outputs together.
kp_scan:
        clrf    kp_row
        movlw   b'00001110'
        movwf   kp_mask
ks_loop:
        movf    kp_mask,W
        banksel TRISD
        movwf   TRISD
        banksel PORTB
        call    delay_10us
        comf    PORTB,W                 ; pressed column reads 0 -> 1
        andlw   b'00011110'             ; RB1-RB4
        movwf   kp_cols
        btfss   STATUS,Z
        goto    ks_hit
        incf    kp_row,F
        bsf     STATUS,C
        rlf     kp_mask,F               ; 1110 -> 1101 -> 1011 -> 0111
        movlw   0x0F
        andwf   kp_mask,F
        movf    kp_row,W
        xorlw   4
        btfss   STATUS,Z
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
        bcf     STATUS,C
        rlf     kp_row,F
        rlf     kp_row,W                ; W = row x 4
        addwf   kp_cols,W
        return
ks_idle:
        banksel TRISD
        movlw   b'00001111'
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
        bsf     ADCON0,GO
rt_wait:
        btfsc   ADCON0,GO
        goto    rt_wait
        movf    ADRESH,W
        movwf   ad_hi
        banksel ADRESL
        movf    ADRESL,W
        banksel PORTA
        movwf   ad_lo
        movlw   0xFE                    ; above 2.5 V is not a real LM35
        andwf   ad_hi,W                 ; reading: clamp it
        btfsc   STATUS,Z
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
        bcf     STATUS,C
        rlf     ac_lo,F
        rlf     ac_hi,F
        decfsz  num_tmp,F
        goto    rt_shift
        bcf     STATUS,C                ; bc = ADC << 1
        rlf     ad_lo,W
        movwf   bc_lo
        rlf     ad_hi,W
        movwf   bc_hi
        movf    bc_lo,W                 ; ac = ac - bc
        subwf   ac_lo,F
        btfss   STATUS,C
        decf    ac_hi,F
        movf    bc_hi,W
        subwf   ac_hi,F
        movf    ad_lo,W                 ; ac = ac - ADC
        subwf   ac_lo,F
        btfss   STATUS,C
        decf    ac_hi,F
        movf    ad_hi,W
        subwf   ac_hi,F
        movlw   0x80                    ; round
        addwf   ac_lo,F
        btfsc   STATUS,C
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
        btfss   STATUS,C
        goto    bd_tens
        movwf   d_ones
        incf    d_hund,F
        goto    bd_hund
bd_tens:
        movlw   10
        subwf   d_ones,W
        btfss   STATUS,C
        return
        movwf   d_ones
        incf    d_tens,F
        goto    bd_tens

lcd_number:                             ; W -> LCD, no leading zeros
        call    bin2dec
        movf    d_hund,W
        btfsc   STATUS,Z
        goto    ln_tens
        addlw   '0'
        call    lcd_data
        movf    d_tens,W
        goto    ln_tens_out
ln_tens:
        movf    d_tens,W
        btfsc   STATUS,Z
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
        btfsc   STATUS,Z
        goto    un_tens
        addlw   '0'
        call    uart_tx
        movf    d_tens,W
        goto    un_tens_out
un_tens:
        movf    d_tens,W
        btfsc   STATUS,Z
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
        btfss   PIR1,TXIF               ; wait for a free TXREG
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
        btfsc   STATUS,Z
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
        btfsc   STATUS,Z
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
        org     0x0500
HalfStep:                               ; RC3..RC0 = IN4..IN1
        addwf   PCL,F
        retlw   b'00000001'             ; IN1
        retlw   b'00000011'             ; IN1 + IN2
        retlw   b'00000010'             ; IN2
        retlw   b'00000110'             ; IN2 + IN3
        retlw   b'00000100'             ; IN3
        retlw   b'00001100'             ; IN3 + IN4
        retlw   b'00001000'             ; IN4
        retlw   b'00001001'             ; IN4 + IN1

KeyMap:                                 ; index = row x 4 + column
        addwf   PCL,F
#if PROTEUS_KEYPAD == 1
        dt      "789/"                  ; Proteus KEYPAD-SMALLCALC
        dt      "456*"
        dt      "123-"
        dt      "C0=+"
#else
        dt      "123A"                  ; 4x4 membrane keypad
        dt      "456B"
        dt      "789C"
        dt      "*0#D"
#endif

        org     0x0600
UartText:
        addwf   PCL,F
M_READY:    dt  "VENDING MACHINE READY", 0x0D, 0x0A, 0
M_HOMEOK:   dt  "HOME FOUND", 0x0D, 0x0A, 0
M_HOMEERR:  dt  "HOME SENSOR NOT FOUND", 0x0D, 0x0A, 0
M_COIN:     dt  "COIN, CREDIT=", 0
M_SOLD:     dt  "SOLD ITEM ", 0
M_TEMPEQ:   dt  ", TEMP=", 0
M_TEMP:     dt  "TEMP=", 0
M_REFUND:   dt  "TIMEOUT, REFUND ", 0

        org     0x0700
LcdText:
        addwf   PCL,F
L_TITLE:    dt  "VENDING MACHINE", 0
L_HOMING:   dt  "FINDING HOME...", 0
L_INSERT:   dt  "INSERT COIN", 0
L_TEMP:     dt  "TEMP:", 0
L_CREDIT:   dt  "CREDIT:", 0
L_SELECT:   dt  "SELECT ITEM 1-8", 0
L_VENDING:  dt  "VENDING ITEM", 0
L_WAIT:     dt  "PLEASE WAIT...", 0
L_TAKE:     dt  "TAKE YOUR ITEM", 0
L_THANKS:   dt  "THANK YOU!", 0
L_INVALID:  dt  "INVALID KEY", 0
L_NOCREDIT: dt  "NO CREDIT", 0
L_TRYAGAIN: dt  "TRY AGAIN", 0
L_TIMEOUT:  dt  "TIME OUT", 0
L_REFUND:   dt  "COINS RETURNED", 0
L_HOMEERR:  dt  "HOME NOT FOUND", 0
L_CHECK:    dt  "CHECK SENSOR", 0

        end
