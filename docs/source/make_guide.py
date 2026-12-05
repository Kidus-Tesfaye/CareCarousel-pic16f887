"""Write the CareCarousel operating and troubleshooting guide.

Usage: python docs/source/make_guide.py <guide.html> [guide.pdf]

With a second argument the page is printed to PDF with Chrome or Edge
(headless), which must be installed.
"""
import html
import math
import pathlib
import shutil
import subprocess
import sys

E = html.escape

CSS = """
@page {
  size: A4; margin: 14mm 15mm 16mm 15mm;
  @bottom-left { content: "CareCarousel: operating and troubleshooting guide";
                 font: 7.5pt "Segoe UI", Arial, sans-serif; color: #777; }
  @bottom-right { content: "Page " counter(page) " of " counter(pages);
                  font: 7.5pt "Segoe UI", Arial, sans-serif; color: #777; }
}
* { box-sizing: border-box; }
body { margin: 0; font-family: "Segoe UI", Arial, sans-serif; font-size: 9.4pt;
       line-height: 1.38; color: #1b1b1b; }
h1 { font-size: 22pt; margin: 0; color: #12305f; letter-spacing: 0.2pt; }
.sub { color: #555; font-size: 10pt; margin: 0.5mm 0 4mm 0; }
.lead { font-size: 10.2pt; margin: 0 0 4mm 0; }
h2 { font-size: 13pt; color: #1f4e9c; margin: 6.5mm 0 2.2mm 0; padding-bottom: 0.8mm;
     border-bottom: 0.45mm solid #1f4e9c; break-after: avoid; }
h3 { font-size: 10.4pt; color: #12305f; margin: 4mm 0 1.4mm 0; break-after: avoid; }
p { margin: 0 0 2.2mm 0; }
ul, ol { margin: 0 0 2.6mm 0; padding-left: 5.5mm; }
li { margin-bottom: 1.1mm; }
table { width: 100%; border-collapse: collapse; margin: 1mm 0 3.2mm 0; font-size: 8.7pt; }
th { text-align: left; font-weight: 600; background: #eaf0f9; color: #12305f;
     border-bottom: 0.4mm solid #1f4e9c; padding: 1.1mm 1.6mm; }
td { border-bottom: 0.2mm solid #d6dbe4; padding: 1.1mm 1.6mm; vertical-align: top; }
tr { break-inside: avoid; }
thead { display: table-header-group; }
td.k { white-space: nowrap; }
.lcd { display: inline-block; font-family: Consolas, "Courier New", monospace; font-size: 8.2pt;
       line-height: 1.18; background: #c9dd73; color: #1f2a0b; border: 0.3mm solid #5d6e22;
       border-radius: 1mm; padding: 0.7mm 1.3mm; white-space: pre; vertical-align: middle; }
.lcd span { display: block; }
.lcdi { font-family: Consolas, "Courier New", monospace; font-size: 8.2pt; background: #c9dd73;
        color: #1f2a0b; border: 0.25mm solid #5d6e22; border-radius: 0.8mm; padding: 0 1mm;
        white-space: pre; }
.lcdi i { font-style: normal; color: #6f7f2c; }
code, .m { font-family: Consolas, "Courier New", monospace; font-size: 8.7pt; background: #eff1f5;
           border-radius: 0.6mm; padding: 0 0.6mm; white-space: nowrap; }
.log { font-family: Consolas, "Courier New", monospace; font-size: 8.3pt; line-height: 1.35;
       background: #1f2530; color: #e8e8e8; border-radius: 1.2mm; padding: 2mm 3mm;
       white-space: pre; margin: 1mm 0 3mm 0; break-inside: avoid; }
.log .c { color: #8fb3e0; }
.box { border-left: 1mm solid; border-radius: 0.8mm; padding: 1.8mm 3mm; margin: 1.5mm 0 3.2mm 0;
       break-inside: avoid; }
.box p:last-child, .box ul:last-child { margin-bottom: 0; }
.warn { border-color: #c62828; background: #fdeeee; }
.note { border-color: #d89a00; background: #fff6dc; }
.tip { border-color: #2e7d32; background: #ecf6ec; }
.facts { width: 100%; font-size: 8.9pt; margin-bottom: 3mm; }
.facts td:first-child { width: 27%; font-weight: 600; color: #12305f; }
.toc { columns: 2; column-gap: 8mm; margin: 0 0 2mm 0; padding-left: 6mm; }
.toc li { margin-bottom: 0.6mm; }
figure { margin: 2mm 0 3.5mm 0; break-inside: avoid; }
figure svg { width: 100%; height: auto; display: block; }
figcaption { font-size: 8.4pt; color: #555; margin-top: 1mm; }
.keep { break-inside: avoid; }
.pb { break-before: page; }
.ref { color: #555; font-size: 8.4pt; }
"""


# ------------------------------------------------------------------ helpers
def lcd(l1, l2=""):
    """A 16x2 LCD as it shows the message (lines padded to 16 characters)."""
    a = E(l1.ljust(16)[:16])
    b = E(l2.ljust(16)[:16])
    return '<span class="lcd"><span>%s</span><span>%s</span></span>' % (a, b)


def lcdi(l1, l2=""):
    """The same message on one line, for use inside a sentence: line 1 │ line 2."""
    s = E(l1.rstrip())
    if l2.strip():
        s += "<i> │ </i>" + E(l2.rstrip())
    return '<span class="lcdi">%s</span>' % s


def table(head, rows, widths=None):
    h = ["<table>"]
    if widths:
        h.append("<colgroup>%s</colgroup>" % "".join('<col style="width:%s">' % w for w in widths))
    h.append("<thead><tr>%s</tr></thead><tbody>" % "".join("<th>%s</th>" % c for c in head))
    for r in rows:
        h.append("<tr>%s</tr>" % "".join("<td>%s</td>" % c for c in r))
    h.append("</tbody></table>")
    return "\n".join(h)


def c(s):
    return "<code>%s</code>" % E(s)


def box(kind, body):
    return '<div class="box %s">%s</div>' % (kind, body)


# --------------------------------------------------------------- drawings
SVG_STYLE = """<style>
 .t { font: 12px "Segoe UI", Arial, sans-serif; fill: #1b1b1b; }
 .ts { font: 10.5px "Segoe UI", Arial, sans-serif; fill: #444; }
 .tb { font: bold 12.5px "Segoe UI", Arial, sans-serif; fill: #12305f; }
 .n { font: bold 17px "Segoe UI", Arial, sans-serif; fill: #12305f; }
 .lt { font: 12px Consolas, "Courier New", monospace; fill: #1f2a0b; white-space: pre; }
</style>
<defs>
 <marker id="ar" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7"
         orient="auto-start-reverse"><path d="M0,0 L10,5 L0,10 z" fill="#1f4e9c"/></marker>
 <pattern id="hatch" width="7" height="7" patternUnits="userSpaceOnUse"
          patternTransform="rotate(45)"><rect width="7" height="7" fill="#e4e4e4"/>
  <line x1="0" y1="0" x2="0" y2="7" stroke="#9a9a9a" stroke-width="2"/></pattern>
</defs>"""


def svg_lcd(x, y, l1, l2, w=126):
    return ('<rect x="%d" y="%d" width="%d" height="40" rx="4" fill="#c9dd73" stroke="#5d6e22" '
            'stroke-width="1.2"/><text x="%d" y="%d" class="lt" xml:space="preserve">%s</text>'
            '<text x="%d" y="%d" class="lt" xml:space="preserve">%s</text>'
            % (x, y, w, x + 8, y + 16, E(l1), x + 8, y + 32, E(l2)))


def arrow(d):
    return ('<path d="%s" fill="none" stroke="#1f4e9c" stroke-width="1.6" '
            'marker-end="url(#ar)"/>' % d)


def fig_carousel():
    cx, cy, R, r0 = 165, 168, 118, 24

    def pt(r, deg):
        a = math.radians(deg)
        return cx + r * math.cos(a), cy + r * math.sin(a)

    s = ['<svg viewBox="0 0 760 340" xmlns="http://www.w3.org/2000/svg">', SVG_STYLE]
    s.append('<text x="10" y="18" class="tb">Top view (at home)</text>')
    # blank sector (position 0) over the drop hole, at the bottom
    a1, a2 = 67.5, 112.5
    p1, p2, p3, p4 = pt(r0, a1), pt(R, a1), pt(R, a2), pt(r0, a2)
    s.append('<path d="M%.1f,%.1f L%.1f,%.1f A%d,%d 0 0 1 %.1f,%.1f L%.1f,%.1f A%d,%d 0 0 0 %.1f,%.1f Z" '
             'fill="url(#hatch)"/>' % (p1 + p2 + (R, R) + p3 + p4 + (r0, r0) + p1))
    s.append('<circle cx="%d" cy="%d" r="%d" fill="none" stroke="#333" stroke-width="1.6"/>' % (cx, cy, R))
    s.append('<circle cx="%d" cy="%d" r="%d" fill="#fff" stroke="#333" stroke-width="1.2"/>' % (cx, cy, r0))
    for k in range(8):
        a = 22.5 + 45 * k
        (x1, y1), (x2, y2) = pt(r0, a), pt(R, a)
        s.append('<line x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f" stroke="#333" stroke-width="1.2"/>'
                 % (x1, y1, x2, y2))
    for deg, lab in ((45, "1"), (0, "2"), (-45, "3"), (-90, "4"), (-135, "5"), (180, "6"), (135, "7")):
        x, y = pt(78, deg)
        s.append('<text x="%.1f" y="%.1f" class="n" text-anchor="middle">%s</text>' % (x, y + 6, lab))
    x, y = pt(62, 90)
    s.append('<text x="%.1f" y="%.1f" class="ts" text-anchor="middle">blank</text>' % (x, y + 4))
    hx, hy = pt(95, 90)
    s.append('<circle cx="%.1f" cy="%.1f" r="10" fill="none" stroke="#c62828" stroke-width="1.6" '
             'stroke-dasharray="3,2"/>' % (hx, hy))
    s.append('<line x1="%.1f" y1="%.1f" x2="%.1f" y2="%d" stroke="#c62828" stroke-width="1"/>'
             % (hx + 7, hy + 7, hx + 40, cy + R + 26))
    s.append('<text x="%.1f" y="%d" class="ts">drop hole, under the blank at home</text>'
             % (hx + 43, cy + R + 30))
    # direction of turn
    q1, q2 = pt(136, -78), pt(136, -28)
    s.append(arrow("M%.1f,%.1f A136,136 0 0 1 %.1f,%.1f" % (q1 + q2)))
    tx, ty = pt(150, -50)
    s.append('<text x="%.1f" y="%.1f" class="ts">turns this way</text>' % (tx, ty))
    s.append('<text x="%.1f" y="%.1f" class="ts">(check on yours)</text>' % (tx + 6, ty + 13))
    # home tab on the carousel and SW3 on the base
    t1, t2 = pt(R, 108), pt(R + 9, 108)
    s.append('<line x1="%.1f" y1="%.1f" x2="%.1f" y2="%.1f" stroke="#12305f" stroke-width="6"/>'
             % (t1 + t2))
    sx, sy = pt(R + 19, 113)
    s.append('<rect x="%.1f" y="%.1f" width="26" height="14" fill="#fff" stroke="#12305f" '
             'stroke-width="1.6"/>' % (sx - 13, sy - 7))
    s.append('<text x="%.1f" y="%.1f" class="ts" text-anchor="end">SW3 home switch</text>' % (sx - 18, sy - 2))
    s.append('<text x="%.1f" y="%.1f" class="ts" text-anchor="end">(U1 pin 38),</text>' % (sx - 18, sy + 11))
    s.append('<text x="%.1f" y="%.1f" class="ts" text-anchor="end">pressed by a tab</text>' % (sx - 18, sy + 24))

    # side view
    ox = 400
    s.append('<text x="%d" y="18" class="tb">Side view (cut through the drop hole)</text>' % ox)
    s.append('<rect x="%d" y="62" width="250" height="38" fill="#f3f6fb" stroke="#333" stroke-width="1.4"/>' % (ox + 10))
    for i in range(1, 6):
        s.append('<line x1="%d" y1="62" x2="%d" y2="100" stroke="#333" stroke-width="1"/>'
                 % (ox + 10 + 42 * i, ox + 10 + 42 * i))
    s.append('<rect x="%d" y="62" width="42" height="38" fill="url(#hatch)" stroke="#333" stroke-width="1"/>' % (ox + 10))
    s.append('<text x="%d" y="54" class="ts">carousel: blank over the hole, compartments beside it</text>' % (ox + 10))
    s.append('<rect x="%d" y="100" width="18" height="12" fill="#bfc6d1" stroke="#333"/>' % (ox - 8))
    s.append('<rect x="%d" y="100" width="262" height="12" fill="#bfc6d1" stroke="#333"/>' % (ox + 46))
    s.append('<text x="%d" y="110" class="ts" text-anchor="end">base plate</text>' % (ox - 12))
    s.append('<line x1="%d" y1="112" x2="%d" y2="236" stroke="#333" stroke-width="1.6"/>' % (ox + 10, ox + 10))
    s.append('<line x1="%d" y1="112" x2="%d" y2="236" stroke="#333" stroke-width="1.6"/>' % (ox + 46, ox + 46))
    s.append('<text x="%d" y="200" class="ts" text-anchor="end">chute</text>' % (ox + 2))
    s.append('<ellipse cx="%d" cy="140" rx="8" ry="5" fill="#fff" stroke="#c62828" stroke-width="1.6"/>' % (ox + 28))
    s.append('<text x="%d" y="144" class="ts" text-anchor="end">pill</text>' % (ox + 2))
    s.append('<rect x="%d" y="160" width="40" height="24" fill="#fff" stroke="#12305f" stroke-width="1.6"/>' % (ox + 52))
    s.append('<text x="%d" y="176" class="ts" text-anchor="middle">U4</text>' % (ox + 72))
    s.append('<line x1="%d" y1="172" x2="%d" y2="172" stroke="#c62828" stroke-width="1.6" '
             'stroke-dasharray="4,3"/>' % (ox + 12, ox + 52))
    s.append('<text x="%d" y="168" class="ts">IR sensor: beam across the chute,</text>' % (ox + 100))
    s.append('<text x="%d" y="181" class="ts">OUT to U1 pin 6 (0 V while a pill passes)</text>' % (ox + 100))
    s.append('<path d="M%d,244 L%d,244 L%d,290 L%d,290 Z" fill="#fff" stroke="#333" stroke-width="1.6"/>'
             % (ox - 6, ox + 62, ox + 54, ox + 2))
    s.append('<text x="%d" y="272" class="ts">cup</text>' % (ox + 70))
    s.append('<rect x="%d" y="112" width="44" height="30" fill="#fff" stroke="#12305f" stroke-width="1.6"/>' % (ox + 160))
    s.append('<text x="%d" y="131" class="ts" text-anchor="middle">M1</text>' % (ox + 182))
    s.append('<line x1="%d" y1="100" x2="%d" y2="112" stroke="#12305f" stroke-width="3"/>' % (ox + 182, ox + 182))
    s.append('<text x="%d" y="128" class="ts">stepper: 1/8 turn per dose</text>' % (ox + 212))
    s.append('<text x="%d" y="141" class="ts">(512 half-steps, about 1 s)</text>' % (ox + 212))
    s.append("</svg>")
    return "".join(s)


def fig_day():
    s = ['<svg viewBox="0 0 760 262" xmlns="http://www.w3.org/2000/svg">', SVG_STYLE]
    xs = (10, 215, 420, 625)
    y = 42
    s.append(svg_lcd(xs[0], y, "NEXT DOSE 08:00", "NOW 07:41  T 24C"))
    s.append(svg_lcd(xs[1], y, "TAP YOUR CARD", "FOR YOUR PILLS"))
    s.append(svg_lcd(xs[2], y, "DISPENSING...", "PLEASE WAIT"))
    s.append(svg_lcd(xs[3], y, "TAKE YOUR PILLS", "COUNTED 03 OF 03"))
    caps = (("Idle", ""), ("Dose due", "green LED blinks, hum each minute"),
            ("Dispensing", "1/8 turn, then 3 s of counting"), ("Done", "shown for 2.5 s"))
    for x, (a, b) in zip(xs, caps):
        s.append('<text x="%d" y="%d" class="t" text-anchor="middle" font-weight="600">%s</text>' % (x + 63, y + 56, a))
        if b:
            s.append('<text x="%d" y="%d" class="ts" text-anchor="middle">%s</text>' % (x + 63, y + 70, b))
    for i, lab in enumerate(("08:00", "user taps card", "pills counted")):
        x1, x2 = xs[i] + 126, xs[i + 1]
        s.append(arrow("M%d,%d L%d,%d" % (x1 + 2, y + 20, x2 - 3, y + 20)))
        s.append('<text x="%d" y="%d" class="ts" text-anchor="middle">%s</text>' % ((x1 + x2) // 2, y + 13, lab))
    s.append(arrow("M%d,%d V16 H%d V%d" % (xs[3] + 63, y, xs[0] + 63, y - 3)))
    s.append('<text x="380" y="12" class="ts" text-anchor="middle">back to idle: the next dose is tomorrow</text>')
    y2 = 182
    s.append(svg_lcd(xs[1], y2, "DOSE MISSED", "CARER INFORMED"))
    s.append(svg_lcd(xs[2], y2, "SEE YOUR CARER", "DOSE PROBLEM"))
    for x, lab in ((xs[1], "30 min, no card"), (xs[2], "no pill seen")):
        s.append(arrow("M%d,%d V%d" % (x + 63, y + 76, y2 - 3)))
        s.append('<text x="%d" y="%d" class="ts">%s</text>' % (x + 69, y + 106, lab))
    s.append('<text x="%d" y="%d" class="ts" text-anchor="middle">red LED, 1 s alarm</text>' % (xs[1] + 63, y2 + 55))
    s.append('<text x="%d" y="%d" class="ts" text-anchor="middle">red LED, alarm; waits until a</text>' % (xs[2] + 63, y2 + 55))
    s.append('<text x="%d" y="%d" class="ts" text-anchor="middle">carer logs in and presses D</text>' % (xs[2] + 63, y2 + 68))
    s.append(arrow("M%d,%d H40 V%d" % (xs[1], y2 + 20, y + 43)))
    s.append('<text x="48" y="%d" class="ts">after 2.5 s</text>' % (y2 + 14))
    s.append("</svg>")
    return "".join(s)


# ----------------------------------------------------------------- content
def page():
    h = []
    a = h.append

    a("<h1>CareCarousel</h1>")
    a('<div class="sub">Operating and troubleshooting guide · PIC16F887 breadboard prototype · '
      "C firmware · ELE3614 portfolio · 5 December 2026</div>")
    a('<p class="lead">CareCarousel is a once-a-day pill dispenser. A carer loads up to seven doses '
      "into a turning carousel and locks the lid. At the dose time the device hums and blinks "
      "green. The user taps their card, the carousel turns one step, and the pills drop down a "
      "chute past an infrared sensor that counts them. A PC on the serial port receives a log of "
      "everything and can change the settings.</p>")
    a(table(["Key facts", ""], [
        ["Firmware", "%s, built 5 December 2026 from the C source in %s. Never program %s "
                     "into the board."
         % (c("hex/carecarousel_c.hex"), c("src/c/"), c("hex/carecarousel_c_sim.hex"))],
        ["Default PIN", c("1234")],
        ["Dose", "08:00, 3 pills, once a day. The dose window is open for 30 minutes."],
        ["Clock", "No clock chip. After every start the time is unknown and no dose is given "
                  "until the PC sets the clock with %s." % c("T,hhmmss,d")],
        ["Carousel", "7 compartments (one dose each) and a blank position that covers the drop "
                     "hole at home."],
        ["Cards", "Up to 4 (carer and user cards): 13.56 MHz MIFARE cards with a 4-byte ID, such "
                  "as the white card and blue tag sold with the RC522 reader."],
        ["Lid", "Locked by the servo. No lid switch: U1 pin 7 (RA5) is wired to the – rail."],
        ["PC link", "9600 baud, 8N1, no flow control. Needed to set the clock, to add the user's "
                    "card and to change the PIN, dose time and pill count."],
    ], ["22%", "78%"]))
    a("<h3>Contents</h3>")
    a('<ol class="toc">' + "".join("<li>%s</li>" % t for t in (
        "The parts and what they do", "Loading the firmware", "Starting up: what to expect",
        "First-time setup", "Carer login, PIN and cards", "Opening and closing the lid",
        "The carousel and the home sensor", "The IR pill sensor", "Normal daily operation",
        "Lights, sounds, alerts and temperature", "The PC link", "Screen messages at a glance",
        "Troubleshooting", "Limits of this prototype")) + "</ol>")

    # 1
    a("<h2>1. The parts and what they do</h2>")
    a("<p>Pin numbers are the PIC's physical pins (U1 pin 38 is pin 38 of the 40-pin chip). "
      "The full wiring is in the schematic and the wiring checklist in <code>docs/</code>.</p>")
    a(table(["Part", "Wired to (U1 pin)", "What it does"], [
        ["U1 PIC16F887", "–", "Runs everything on its 4 MHz internal oscillator. Keeps the "
                             "cards, PIN and settings in its EEPROM."],
        ["LCD1 16×2 display", "RE0, RE1, RD4–RD7 (8, 9, 27–30)", "Shows every message. RV1 sets "
                                                                 "the contrast."],
        ["KP1 4×4 keypad", "rows RD0–RD3 (19–22), columns RB1–RB4 (34–37)",
         "PIN entry and the carer menu. Ignored at other times."],
        ["U5 RFID reader (3.3 V)", "RE2, RA6, RA7 through dividers; RA3 (10, 14, 13, 5)",
         "Reads the user's and the carer's cards."],
        ["M1 stepper + U3 ULN2003", "RC0–RC3 (15–18)", "Turns the carousel. Its coil also "
                                                       "makes the alarm hum."],
        ["SW3 home switch", "RB5 (38)", "Closes when the carousel is at home."],
        ["U4 IR sensor", "RA4 (6)", "Counts the pills falling down the chute."],
        ["M2 servo", "RC4 (23) through R6", "Lid latch: locks and unlocks the lid."],
        ["U2 DHT11", "RA0 (2), with R13 10 kΩ to +5 V", "Measures the storage temperature."],
        ["SW2 big button", "RB0 (33)", "Short press: next dose time. Hold for 2.5 s: HELP."],
        ["D2 green, D3 red", "RA1, RA2 (3, 4)", "Green blinks while a dose is due. Red stays "
                                                "on while an alert is open."],
        ["SW1 reset button", "MCLR (1)", "Restarts the PIC."],
        ["J3 USB-TTL adapter", "RC6 TX (25), RC7 RX (26)", "Sends the log to the PC and takes "
                                                           "its commands."],
        ["RA5 (lid switch input)", "7, wired to the – rail", "Not used. Must be tied to ground "
                                                             "(section 6)."],
    ], ["21%", "33%", "46%"]))

    # 2
    a("<h2>2. Loading the firmware</h2>")
    a('<ol class="steps">'
      "<li>Power the board from the 5 V adapter (J1).</li>"
      "<li>Plug the PICkit 4 into J2 with its ▲ arrow at pin 1 (VPP).</li>"
      "<li>In MPLAB IPE choose device <b>PIC16F887</b> and tool <b>PICkit 4</b>. Under "
      "<b>Power</b> (left side), untick <b>Power Target Circuit from Tool</b>: the PICkit can "
      "only supply about 50 mA.</li>"
      "<li>Click <b>Connect</b>. The output should say the target device PIC16F887 was found, "
      "with no red errors.</li>"
      "<li>Under <b>Hex File</b>, browse to %s.</li>"
      "<li>Click <b>Program</b> and wait for programming to complete.</li>"
      "<li>The board restarts. If nothing happens, press SW1 or unplug the PICkit.</li>"
      "</ol>" % c("hex/carecarousel_c.hex"))
    a(box("note", "<p><b>Programming erases the PIC's EEPROM.</b> The cards, PIN, dose time and "
                  "pill count go back to their defaults (log %s), so set up the carer card "
                  "again (section 4).</p>" % c("EEPROM,DEFAULTS")))
    a(box("warn", "<p><b>Never program %s.</b> In that build, anyone with a serial cable can "
                  "“tap” the carer card. It is only for SimulIDE.</p>" % c("carecarousel_c_sim.hex")))
    a("<p>After a change to the source in <code>src/c/</code>, rebuild with the MPLAB XC8 "
      "compiler from the repository folder: "
      "<code>xc8-cc -mcpu=16F887 -O2 -mresetbits -o carecarousel_c.hex src/c/*.c</code>, then "
      "copy <code>carecarousel_c.hex</code> into <code>hex/</code>. Add <code>-mdfp=…</code> if "
      "the compiler cannot find the device (see the README). If IPE reports an error, "
      "see 13.1.</p>")

    # 3
    a("<h2>3. Starting up: what to expect</h2>")
    a("<p>The screen shows %s for a moment, then one of these:</p>" % lcdi("CARECAROUSEL", "STARTING..."))
    a(table(["Screen", "Meaning"], [
        [lcd("SETUP: TAP THE", "CARER CARD"), "No carer card is stored yet (the first start "
                                              "after programming). See section 4."],
        [lcd("SET THE CLOCK", "FROM THE PC"), "Normal after every start: the time is unknown, so "
                                              "no dose is given until the PC sends %s "
                                              "(section 11)." % c("T,hhmmss,d")],
        [lcd("REFILL NEEDED", "CARER INFORMED"), "The clock is set, but the carousel isn't "
                                                 "homed, or all 7 compartments are used. No "
                                                 "dose can start until a refill (7.4)."],
        [lcd("NEXT DOSE 08:00", "NOW 07:55  T 23C"), "Ready. It shows the dose time, the clock "
                                                     "and the temperature."],
        [lcd("SEE YOUR CARER", "DOSE PROBLEM"), "Power was lost while the carousel was turning "
                                                "(log %s). A carer must log in (13.8)."
         % c("FAULT,RESET")],
    ], ["30%", "70%"]))
    a('<div class="keep">' + "<p>The servo moves to the locked position at every start. The terminal (section 11) shows:</p>")
    a('<div class="log">RESET,POWER*26        <span class="c">why it started: POWER, MCLR (SW1), BROWNOUT or WATCHDOG</span>\n'
      'READY*4B\n'
      'EEPROM,DEFAULTS*34    <span class="c">only on the first start after programming</span>\n'
      'LID,LOCKED*67        <span class="c">the servo locked the lid</span>\n'
      'RFID,92*3E            <span class="c">the reader answered (91 or 92; copies of the chip may differ)</span></div>' + '</div>')
    a("<p>Each log line ends with <code>*</code> and two hex digits: a checksum, the XOR of all "
      "the characters before it.</p>")
    a(box("note", "<p><b>The clock.</b> The PIC has no clock chip, so after every start it "
                  "doesn't know the time. It shows %s and gives no dose until the PC sends %s, "
                  "so a power cut can never bring a dose at the wrong time. For example, %s is "
                  "Monday 07:55:00; the reply is %s. The weekday of the last dose is kept in "
                  "EEPROM, so setting the clock to that day again never brings a second dose. The "
                  "clock runs on the PIC's internal oscillator, which can drift by up to about 15 "
                  "minutes a day, so send %s again once a day.</p>"
                  % (lcdi("SET THE CLOCK", "FROM THE PC"), c("T,hhmmss,d"), c("T,075500,1"),
                     c("TIME,MON,0755"), c("T"))))

    # 4
    a("<h2>4. First-time setup</h2>")
    a('<ol class="steps">'
      "<li>Program the board (section 2). The screen shows %s.</li>"
      "<li>Tap the card that will be the carer's: %s. The first card tapped on a new board "
      "always becomes the carer card. Then the screen shows %s.</li>"
      "<li>Set the clock from the PC (section 11): send %s with the real time and day "
      "(this example is Monday 07:55:00). The log shows %s and the screen %s until the "
      "carousel is loaded.</li>"
      "<li>Log in: tap the carer card, type <b>1 2 3 4</b> and press <b>#</b>. The menu shows %s.</li>"
      "<li>Add the user's card (needs the PC): send %s. The screen shows %s. Tap the user's "
      "card. The log shows %s.</li>"
      "<li>Optional, from the PC: %s (dose time), %s (pills per dose), %s (new PIN).</li>"
      "<li>Load the carousel (7.4).</li>"
      "<li>Shut the lid and press <b>D</b>. The lid locks and the screen shows %s.</li>"
      "</ol>" % (lcdi("SETUP: TAP THE", "CARER CARD"), lcdi("CARER CARD SAVED", "PIN IS 1234"),
                 lcdi("SET THE CLOCK", "FROM THE PC"), c("T,075500,1"), c("TIME,MON,0755"),
                 lcdi("REFILL NEEDED", "CARER INFORMED"),
                 lcdi("1 OPEN LID", "2 REFILL  D EXIT"), c("LU"), lcdi("TAP THE NEW CARD", ""),
                 c("CARD,SAVED,U"), c("D,0800"), c("N,3"), c("P,4821"),
                 lcdi("NEXT DOSE 08:00", "NOW 07:57  T 23C")))
    a(box("warn", "<p><b>Without the PC link</b> the board keeps the defaults (08:00, 3 pills, "
                  "PIN 1234) but cannot set its clock or learn the user's card, so no dose can be "
                  "given. If the PIC doesn't answer the PC, see 13.5.</p>"))

    # 5
    a("<h2>5. Carer login, PIN and cards</h2>")
    a("<h3>5.1 Logging in</h3>")
    a('<ol class="steps">'
      "<li>Tap the carer card. The screen shows %s.</li>"
      "<li>Type the four digits. Each one shows as a star; the digits never appear.</li>"
      "<li>Press <b>#</b>. The menu appears and the log shows %s.</li></ol>"
      % (lcdi("ENTER PIN  #=OK", ""), c("CARER,IN,MON,0755")))
    a("<p>While typing, <b>*</b> clears what you typed and <b>#</b> checks it. After 30 s "
      "without a key, the screen goes back to where it was. Logging in also clears any open "
      "alert (the red LED goes off) and the fault screen.</p>")
    a('<div class="keep"><h3>5.2 The carer menu</h3>')
    a(table(["Key", "What it does", "Screen"], [
        ["<b>1</b>", "Unlocks the lid (section 6).", lcd("LID UNLOCKED", "2 REFILL  D EXIT")],
        ["<b>2</b>", "Refill: turns the carousel to its home position (7.4).",
         lcd("HOMING...", "PLEASE WAIT") + " then " + lcd("REFILL DONE", "NEXT: SLOT 1")],
        ["<b>D</b>", "Ends the session. The lid locks.", "the idle screen"],
        ["any other", "Keeps the session open; nothing else.", "no change"],
    ], ["10%", "40%", "50%"]))
    a("<p>The session also ends by itself 60 s after the last key (log %s). Tapping the carer "
      "card again restarts the 60 s.</p></div>" % c("CARER,OUT,MON,0756"))
    a("<h3>5.3 Wrong PIN and lockouts</h3>")
    a("<ul><li>A wrong PIN shows %s. Type the PIN again straight away; there's no need to tap "
      "the card again. The log shows %s, where the last number counts the tries.</li>"
      "<li>The third wrong PIN in a row locks the keypad: %s, a 1 s alarm and %s in the log. "
      "Tapping the card during the lockout shows the same screen again.</li>"
      "<li>The first lockout lasts 1 minute, and each further one doubles: 2, 4, 8, then "
      "16 minutes. The right PIN resets this. Restarting doesn't help: until the right PIN is "
      "entered, every start begins with a 1-minute lockout.</li></ul>"
      % (lcdi("WRONG PIN", ""), c("PINFAIL,MON,0755,1"), lcdi("PIN LOCKED", "TRY AGAIN LATER"),
         c("LOCKOUT,MON,0755")))
    a('<div class="keep"><h3>5.4 Saving a new PIN (needs the PC)</h3>')
    a("<p>The PIN is kept in the PIC's EEPROM, so it survives power cuts and restarts. "
      "Programming the PIC sets it back to 1234.</p>")
    a('<ol class="steps"><li>Log in with the card and the current PIN.</li>'
      "<li>From the PC, send %s: a P, a comma and exactly four digits. The reply %s means the "
      "new PIN is saved.</li>"
      "<li>Press <b>D</b>, then log in again with the new PIN to check it.</li></ol>"
      % (c("P,4821"), c("OK")))
    a("<p>%s means no carer session is open: log in first (the session closes 60 s after the "
      "last key). %s means the line wasn't exactly P, comma, four digits. A forgotten PIN can "
      "only be reset by programming the PIC again, which also erases the cards and settings. "
      "This firmware can't change the PIN from the keypad.</p></div>" % (c("DENIED"), c("ERR")))
    a('<div class="keep"><h3>5.5 Adding and removing cards (needs the PC, carer logged in)</h3>')
    a(table(["Send", "Then", "Result"], [
        [c("LU"), "tap the new card", "a user card (log %s)" % c("CARD,SAVED,U")],
        [c("LC"), "tap the new card", "another carer card (log %s)" % c("CARD,SAVED,C")],
        [c("X"), "–", "removes every card, the carer's too. When the session ends, the screen "
                      "asks for a new carer card."],
    ], ["12%", "22%", "66%"]))
    a("<ul><li>At most 4 cards are stored; a fifth gives %s. A card that is already stored "
      "keeps its place and takes the new role.</li>"
      "<li><b>After LU or LC, tap only the new card.</b> Tapping the carer card turns it into a "
      "user card. If no carer card is left, the board asks for a new one when the session "
      "ends.</li></ul></div>" % c("CARD,FULL"))

    # 6
    a("<h2>6. Opening and closing the lid</h2>")
    a(table(["", "Steps", "What you see"], [
        ["<b>Open</b>", "Log in (card, PIN, #), then press <b>1</b>. The servo turns to the "
                        "unlocked position. Open the lid.",
         lcd("LID UNLOCKED", "2 REFILL  D EXIT") + "<br>log " + c("LID,UNLOCKED,MON,0755")],
        ["<b>Close</b>", "Shut the lid, then press <b>D</b> (or wait 60 s). The servo turns to "
                         "the locked position.",
         "the idle screen<br>log " + c("LID,LOCKED")],
    ], ["10%", "50%", "40%"]))
    a(box("warn", "<p><b>There is no lid switch, so the PIC can't tell whether the lid is "
                  "shut.</b> It locks as soon as the session ends, even with the lid open, and "
                  "then the arm can't latch. Always shut the lid before pressing D. To keep the "
                  "session open while you work, press an unused key (0, for example) now and "
                  "then.</p>"))
    a("<ul><li><b>How the lock holds.</b> The servo gets 1 s of pulses after each move, then "
      "rests. Resting stops jitter and saves power, but a resting SG90 holds only by its gear "
      "friction. Shape the latch so that pulling the lid pushes along the arm towards its pivot, "
      "not sideways.</li>"
      "<li><b>Adjusting the positions.</b> %s and %s near the top of "
      "<code>src/c/carecarousel.h</code> are pulse widths in microseconds (1.0 ms and 2.0 ms). "
      "Change them, rebuild and program again. Most SG90 and MG90S servos accept about "
      "500–2500 µs. If the arm hits a stop, the servo buzzes and draws a lot of current, so move "
      "the value back a little.</li>"
      "<li><b>Keep U1 pin 7 (RA5) wired to the – rail.</b> If it is left open, the PIC sees a "
      "lid that opens by itself and shows %s, and a refill asks %s.</li></ul>"
      % (c("#define SRV_LOCK 1000u"), c("#define SRV_UNLOCK 2000u"), lcdi("TAMPER ALARM", "LID FORCED OPEN"),
         lcdi("CLOSE THE LID", "THEN PRESS 2")))

    # 7
    a('<h2>7. The carousel and the home sensor</h2>')
    a('<figure>%s<figcaption>Figure 1. The carousel at home. Compartments are numbered in the '
      "order they reach the hole. The drawing assumes the carousel turns clockwise seen from "
      "above; if yours turns the other way, number them the other way round.</figcaption></figure>"
      % fig_carousel())
    a("<h3>7.1 How the carousel is laid out</h3>")
    a("<p>The carousel has 8 positions, each 1/8 of a turn (512 motor half-steps) apart. "
      "Position 0 is a blank with no compartment: at home it covers the drop hole. Positions 1 "
      "to 7 are the compartments, one dose each, used in order: each dose turns the carousel one "
      "position and drops the next compartment's pills.</p>")
    a("<h3>7.2 The home sensor (SW3)</h3>")
    a("<ul><li>A limit switch fixed beside the carousel. A tab on the carousel presses it when "
      "the blank is over the hole. It is the only way the PIC can know where the carousel "
      "is.</li>"
      "<li>Wiring: <b>COM</b> to U1 pin 38 (RB5), <b>NO</b> to the – rail, NC unused. The PIC's "
      "internal pull-up holds the pin at 5 V; pressing the switch pulls it to 0 V, which means "
      "“at home”.</li>"
      "<li>The PIC reads it only while homing during a refill. During a dose it ignores the "
      "switch and counts motor steps instead.</li>"
      "<li>Any sensor that pulls pin 38 to 0 V at home works the same way, such as a slotted "
      "optical sensor or a Hall-effect module with a magnet on the carousel (VCC to +5 V, GND "
      "to the – rail, OUT to pin 38).</li>"
      "<li>If the compartments don't line up with the hole after homing, move the switch or "
      "the tab along the rim until they do.</li></ul>")
    a('<div class="keep"><h3>7.3 What moves the carousel</h3>')
    a(table(["What", "When", "How far", "Time"], [
        ["Refill (homing)", "Menu key <b>2</b>", "Until the home switch closes, at most one "
                                                 "full turn", "up to about 8 s"],
        ["Dose", "The user's card in the dose window", "Exactly one position (1/8 turn)",
         "about 1 s"],
    ], ["20%", "30%", "34%", "16%"]))
    a("<p>Nothing else moves it, and there is no manual jog. Between moves the motor is "
      "switched off, so the carousel can be turned by hand. Don't: the PIC then loses track of "
      "the position. If it happens, do a refill before the next dose. If the carousel turns the "
      "wrong way for your mechanism, swap IN1 with IN4 and IN2 with IN3 at the ULN2003 board; "
      "the compartment order then reverses too.</p></div>")
    a('<div class="keep"><h3>7.4 Loading pills (refill)</h3>')
    a('<ol class="steps">'
      "<li>Log in (card, PIN, #).</li>"
      "<li>Press <b>1</b> to unlock the lid. Open it and take out any pills left in the "
      "compartments.</li>"
      "<li>Press <b>2</b>. The screen shows %s. Keep your fingers clear: the carousel turns "
      "until the tab presses the switch. Then it shows %s (log %s).</li>"
      "<li>Put one dose in each of compartments 1 to 7. Compartment 1 is the first to reach "
      "the hole (figure 1).</li>"
      "<li>Shut the lid, then press <b>D</b>. The lid locks and the screen shows the next "
      "dose.</li></ol>"
      % (lcdi("HOMING...", "PLEASE WAIT"), lcdi("REFILL DONE", "NEXT: SLOT 1"), c("REFILL,OK")))
    a(box("note", "<p><b>Home first, then fill.</b> Homing can turn the carousel almost a full "
                  "turn, which carries every compartment over the hole. After the seventh dose "
                  "the screen shows %s and no dose starts until the next refill.</p>"
          % lcdi("REFILL NEEDED", "CARER INFORMED")) + "</div>")
    a("<h3>7.5 Testing the home switch</h3>")
    a("<p>Log in and press <b>2</b>, then press SW3 by hand while %s shows: the motor must stop "
      "at once and the screen shows %s. If the switch is already pressed when you press 2, the "
      "refill finishes at once without turning, which is correct. If nothing presses the switch "
      "within one turn (about 8 s), the screen shows %s and the log %s; see 13.6.</p>"
      % (lcdi("HOMING...", "PLEASE WAIT"), lcdi("REFILL DONE", "NEXT: SLOT 1"),
         lcdi("HOME NOT FOUND", "CHECK SENSOR"), c("FAULT,HOME")))

    # 8
    a("<h2>8. The IR pill sensor</h2>")
    a("<ul><li>U4 (an FC-51 type module) sits beside the chute under the drop hole, facing "
      "across it (figure 1). It shines infrared light and looks for a reflection. While "
      "something is in front of it, its OUT pin goes to 0 V and its own LED lights. OUT goes to "
      "U1 pin 6 (RA4).</li>"
      "<li>It is watched only during a dose: from the moment the carousel starts turning until "
      "3 s after it stops, about 4 s in all.</li>"
      "<li>The PIC samples it every 2 ms. A pill counts as soon as it blocks the beam, and the "
      "next pill counts once the beam has been clear for at least 4 ms. Two pills that fall "
      "together count as one.</li></ul>")
    a(table(["Pills seen", "Screen", "Log", "Meaning"], [
        ["as many as expected", lcd("TAKE YOUR PILLS", "COUNTED 03 OF 03"), c("DISP,MON,0800,3,3"),
         "Normal: counted, then expected."],
        ["more or fewer, not 0", lcd("TAKE YOUR PILLS", "COUNTED 02 OF 03"), c("DISP,MON,0800,2,3"),
         "Shown and logged, but not a fault. The carer should check the log."],
        ["none", lcd("SEE YOUR CARER", "DOSE PROBLEM"), c("FAULT,EMPTY,MON,0800"),
         "A fault: red LED and alarm. No more doses until a carer logs in and presses D."],
    ], ["16%", "27%", "25%", "32%"]))
    a("<p>The compartment counts as used even if nothing fell, so the next dose uses the next "
      "compartment.</p>")
    a("<p><b>Setting it up.</b> Turn the module's small potentiometer until its LED is off with "
      "the chute empty and lights when you hold a pill in the chute. If the LED stays on with "
      "the chute empty, the sensor sees the far wall: turn the potentiometer back, or make that "
      "wall matt black.</p>")

    # 9
    a('<h2>9. Normal daily operation</h2>')
    a('<figure>%s<figcaption>Figure 2. A day with the default settings. The hum comes from the '
      "stepper motor (section 10).</figcaption></figure>" % fig_day())
    a(table(["When", "Screen", "What happens"], [
        ["At the dose time", lcd("TAP YOUR CARD", "FOR YOUR PILLS"),
         "The green LED blinks and the motor gives a short hum, again every minute (log %s). "
         "Tap the card flat on the reader, 1–3 cm away, for about a second." % c("DUE,MON,0800")],
        ["During the dose", lcd("DISPENSING...", "PLEASE WAIT") + "<br>"
         + lcd("TAKE YOUR PILLS", "COUNTED 03 OF 03"),
         "The first screen for about 4 s while the carousel turns and the IR sensor counts, then "
         "the second for 2.5 s. Take the pills from the cup."],
        ["Before the dose time", lcd("NOT YET", "NEXT DOSE 08:00"),
         "Shown when the card is tapped early (log %s)." % c("EARLY,MON,0755")],
        ["After the dose", lcd("DOSE ALREADY", "TAKEN TODAY"),
         "Shown when the card is tapped again. There is one dose a day."],
        ["No tap within 30 min", lcd("DOSE MISSED", "CARER INFORMED"),
         "Red LED, 1 s alarm (log %s). The pills stay in the carousel: the next dose gives that "
         "compartment, because compartments go in order, not by weekday." % c("MISSED,MON,0830")],
        ["Big button, short press", lcd("NEXT DOSE 08:00", "TODAY"),
         "Shown for 2.5 s (TOMORROW once today's dose is done)."],
        ["Big button, held 2.5 s", lcd("HELP SENT", "CARER INFORMED"),
         "Red LED, 1 s alarm (log %s). The carer is told only through the PC log, the red LED "
         "and the hum." % c("HELP,MON,0805")],
    ], ["19%", "26%", "55%"]))
    a("<p>Cards and the big button only change the screen when it shows the idle, dose or fault "
      "screen. During a message, the PIN entry or homing, they are ignored, although a held "
      "button is still logged as HELP. The reader ignores the same card for 1.5 s after reading "
      "it.</p>")

    # 10
    a("<h2>10. Lights, sounds, alerts and temperature</h2>")
    a(table(["Signal", "Meaning"], [
        ["Green LED blinking", "A dose is due."],
        ["Red LED on", "An alert is open: HELP, dose missed, dose problem, too hot, too cold "
                       "or no answer from the temperature sensor. "
                       "It goes off when a carer logs in."],
        ["Short hum (0.2 s)", "A dose has come due; it repeats every minute while the dose is due."],
        ["Long hum (1 s)", "HELP, dose missed, dose problem, or a PIN lockout."],
        ["Motor humming while still", "Normal. There is no buzzer: the alarm drives one motor "
                                      "coil at 500 Hz (IN3). It is silent while the carousel moves."],
    ], ["26%", "74%"]))
    a("<p><b>Temperature.</b> The DHT11 is read every 30 seconds, the first time 2 seconds "
      "after start-up (until then the screen shows <code>T --C</code>). It is accurate to about "
      "2&nbsp;°C. The idle screen shows it (<code>T 23C</code>) and the log records it every 10 "
      "minutes (%s). At 30&nbsp;°C or more the log shows %s (cleared below 29&nbsp;°C); at "
      "15&nbsp;°C or less, %s (cleared above 16&nbsp;°C). Both turn on the red LED. They don't "
      "stop doses. If the DHT11 doesn't answer three times in a row, the log shows %s, the red "
      "LED comes on and the screen shows <code>T --C</code>. A reading is skipped while the "
      "carousel or the servo moves, and a PC command sent at the exact moment of a reading "
      "(5 ms) can be lost: send it again.</p>"
      % (c("TEMP,23C"), c("HEAT,31C"), c("COLD,14C"), c("TEMP,ERR")))
    a("<p><b>Faults.</b> %s appears after %s (no pill seen) or %s (power lost during a dose). "
      "The board gives no dose while it shows; user cards are ignored. A carer logs in and "
      "presses D to clear it. After %s, press 2 to re-home as well, or the fault comes back at "
      "every start.</p>" % (lcdi("SEE YOUR CARER", "DOSE PROBLEM"), c("FAULT,EMPTY"),
                           c("FAULT,RESET"), c("FAULT,RESET")))

    # 11
    a('<h2>11. The PC link</h2>')
    a("<p>Wire the USB-TTL adapter (J3): <b>TXD</b> to U1 pin 26 (RX), <b>RXD</b> to U1 pin 25 "
      "(TX), <b>GND</b> to the – rail, and leave its 5V pin unconnected. In the terminal "
      "program, use the adapter's COM port (Device Manager, Ports): <b>9600 baud, 8 data bits, "
      "no parity, 1 stop bit, no flow control</b>.</p>")
    a("<p><b>PuTTY:</b> connection type Serial, speed 9600. Under Connection, Serial set Flow "
      "control to None. Under Terminal set Local echo and Local line editing to Force on, so you "
      "can see and correct what you type. Without them nothing appears as you type, because the "
      "PIC doesn't echo. End each command with Enter (CR or LF both work; lower case is "
      "fine).</p>")
    a(table(["Command", "When", "What it does", "Reply"], [
        [c("T,hhmmss,d"), "any time", "Sets the clock. d = 1 (Mon) to 7 (Sun). Example: "
                                      "%s is Thursday 14:30:00." % c("T,143000,4"),
         c("TIME,THU,1430")],
        [c("S"), "any time", "Status line (see below).", c("STATUS,...")],
        [c("F"), "any time", "Fast demo clock on or off: 1 s counts as 1 minute.",
         c("FAST,1") + " / " + c("FAST,0")],
        [c("D,hhmm"), "carer session", "Dose time, e.g. %s." % c("D,0930"), c("OK")],
        [c("N,n"), "carer session", "Pills per dose, 1 to 9.", c("OK")],
        [c("P,nnnn"), "carer session", "New PIN (5.4).", c("OK")],
        [c("LU") + " / " + c("LC"), "carer session", "The next card tapped is stored as a "
                                                     "user / carer card (5.5).",
         c("OK") + ", then " + c("CARD,SAVED,U")],
        [c("X"), "carer session", "Removes every card.", c("OK")],
    ], ["15%", "14%", "47%", "24%"]))
    a("<p>Other replies: %s means the line wasn't in the exact format; %s means the command needs "
      "a carer session, so log in first. PC commands don't keep the session open (only LU and LC "
      "do), so press an unused key on the keypad now and then.</p>" % (c("ERR"), c("DENIED")))
    a("<p><b>Status line:</b> %s gives the day and time, the next compartment (0 = not homed, "
      "8 = empty), the dose time, the pills per dose, the temperature and the lid "
      "(L locked, U unlocked).</p>" % c("STATUS,MON,0755,1,0800,3,23C,L"))
    a('<h3>Log lines</h3>')
    a(table(["Line", "Meaning"], [
        [c("RESET,POWER") + " " + c("MCLR") + " " + c("BROWNOUT") + " " + c("WATCHDOG"),
         "Why the PIC started: power on, reset button, supply below 4.0 V, program stuck for 2 s."],
        [c("READY"), "Start-up finished."],
        [c("EEPROM,DEFAULTS"), "The settings were blank (after programming) and got their defaults."],
        [c("TIME,MON,0755"), "The clock was set by T."],
        [c("RFID,92"), "The reader's version: 91 or 92 for a genuine chip; 00 or FF means no answer."],
        [c("LID,LOCKED") + " " + c("LID,UNLOCKED,MON,0755"), "The servo moved."],
        [c("CARD,CARER,SAVED"), "The first card became the carer card."],
        [c("CARD,SAVED,U") + " " + c("CARD,SAVED,C"), "A card was stored after LU or LC."],
        [c("CARD,UNKNOWN,MON,0755"), "A card that isn't stored was tapped."],
        [c("CARD,FULL"), "Four cards are stored already."],
        [c("CARER,IN,MON,0755") + " " + c("CARER,OUT,..."), "A carer session started or ended."],
        [c("PINFAIL,MON,0755,2") + " " + c("LOCKOUT,..."), "A wrong PIN (try number); the third "
                                                            "one locks the keypad."],
        [c("REFILL,OK") + " " + c("FAULT,HOME"), "Homing worked; the home switch wasn't found "
                                                 "within one turn."],
        [c("DUE,MON,0800"), "The dose time was reached."],
        [c("EARLY,MON,0755"), "The user's card was tapped outside the window (too early, or "
                              "already taken)."],
        [c("DISP,MON,0800,3,3"), "A dose was given: pills counted, pills expected."],
        [c("FAULT,EMPTY,MON,0800"), "A dose was given but no pill crossed the beam."],
        [c("MISSED,MON,0830"), "Nobody tapped within 30 minutes."],
        [c("FAULT,RESET"), "Power was lost while the carousel was turning."],
        [c("HELP,MON,0805"), "The big button was held."],
        [c("TEMP,ERR"), "The DHT11 didn't answer three times in a row (13.9)."],
        [c("TEMP,23C") + " " + c("HEAT,31C") + " " + c("COLD,14C"), "Temperature every 10 "
                                                                    "minutes; too hot; too cold."],
        [c("LID,OPEN") + " " + c("LID,CLOSED") + " " + c("TAMPER"), "Lid switch only: not seen "
                                                                    "with pin 7 tied to ground."],
    ], ["40%", "60%"]))

    # 12
    a('<h2>12. Screen messages at a glance</h2>')
    rows = [
        ("CARECAROUSEL", "STARTING...", "Starting up."),
        ("SETUP: TAP THE", "CARER CARD", "No carer card is stored: the next card tapped "
                                         "becomes the carer card (4)."),
        ("CARER CARD SAVED", "PIN IS 1234", "The carer card was stored."),
        ("REFILL NEEDED", "CARER INFORMED", "Not homed, or all compartments used: refill (7.4)."),
        ("NEXT DOSE 08:00", "NOW 07:55  T 23C", "Idle: dose time, clock and temperature."),
        ("NEXT DOSE 08:00", "TODAY", "After a short press on the big button (TOMORROW once "
                                     "today's dose is done)."),
        ("TAP YOUR CARD", "FOR YOUR PILLS", "The dose is due (9)."),
        ("DISPENSING...", "PLEASE WAIT", "The carousel is turning and the pills are being counted."),
        ("TAKE YOUR PILLS", "COUNTED 03 OF 03", "Dose given: pills counted OF pills expected (8)."),
        ("NOT YET", "NEXT DOSE 08:00", "The user's card before the dose time."),
        ("DOSE ALREADY", "TAKEN TODAY", "The user's card after today's dose."),
        ("DOSE MISSED", "CARER INFORMED", "Nobody tapped within 30 minutes."),
        ("SEE YOUR CARER", "DOSE PROBLEM", "Fault: no pill seen, or power lost during a dose. "
                                           "A carer must log in (13.8)."),
        ("UNKNOWN CARD", "", "That card isn't stored."),
        ("HELP SENT", "CARER INFORMED", "The big button was held; HELP is in the PC log."),
        ("ENTER PIN  #=OK", "      ****", "Type the PIN: * clears, # checks."),
        ("WRONG PIN", "", "Type it again."),
        ("PIN LOCKED", "TRY AGAIN LATER", "Locked after three wrong PINs (5.3)."),
        ("1 OPEN LID", "2 REFILL  D EXIT", "The carer menu."),
        ("LID UNLOCKED", "2 REFILL  D EXIT", "The carer menu, with the lid unlocked."),
        ("TAP THE NEW CARD", "", "After LU or LC: tap the card to add."),
        ("HOMING...", "PLEASE WAIT", "Refill: the carousel is turning to home."),
        ("REFILL DONE", "NEXT: SLOT 1", "Homed; compartment 1 is next."),
        ("HOME NOT FOUND", "CHECK SENSOR", "The home switch didn't close within one turn (13.6)."),
        ("TAMPER ALARM", "LID FORCED OPEN", "U1 pin 7 isn't tied to ground (13.7)."),
        ("CLOSE THE LID", "THEN PRESS 2", "U1 pin 7 isn't tied to ground (13.7)."),
        ("SET THE CLOCK", "FROM THE PC", "The time is unknown (after every start): send "
                                         "T,hhmmss,d from the PC (11). No dose until then."),
    ]
    a(table(["Screen", "Meaning"], [[lcd(x, y), m] for x, y, m in rows], ["30%", "70%"]))

    # 13
    a('<h2 class="pb">13. Troubleshooting</h2>')
    a("<p>Start with the log: the line just before the problem usually names it. After any "
      "wiring change, press SW1, because the reader is only set up at start-up. Measure "
      "voltages with the meter's black probe on the – rail.</p>")

    def trouble(title, rows):
        a('<div class="keep"><h3>%s</h3>' % title)
        a(table(["What you see", "Likely cause", "What to check"], rows, ["27%", "22%", "51%"])
          + "</div>")

    trouble("13.1 Programming (MPLAB IPE)", [
        ["“Vpp voltage failed to reach the requested value”", "Something holds MCLR (pin 1) "
         "down, or the cable is in the wrong place.",
         "Pull the VPP wire and click Connect: if the error changes, the fault is on the board. "
         "SW1: a 4-leg button has two legs joined inside, so use diagonally opposite legs. R1 is "
         "10 kΩ (brown-black-orange) from pin 1 to +5 V, with no capacitor on pin 1. PICkit ▲ at "
         "pin 1: 1 VPP to pin 1, 2 VDD to +5 V, 3 GND, 4 PGD to pin 40, 5 PGC to pin 39. Power "
         "from the adapter, with Power Target Circuit from Tool unticked."],
        ["Device ID read as 0, or no target found", "No power, no common ground, or the data "
                                                    "lines.",
         "Adapter on. PICkit pin 2 to the + rail and pin 3 to the – rail. PGD to pin 40 and PGC "
         "to pin 39, not swapped. 5 V on pins 11 and 32, 0 V on pins 12 and 31."],
        ["Programs, but the board does nothing", "PIC held in reset, or the wrong file.",
         "Press SW1 or unplug the PICkit. Check that the file is %s." % c("hex/carecarousel_c.hex")],
    ])
    trouble("13.2 Power and restarts", [
        [c("RESET,BROWNOUT") + ", or " + lcdi("CARECAROUSEL", "STARTING...") + " over and over",
         "The 5 V rail dipped below 4.0 V.",
         "Power from the 5 V 2 A adapter, not the PICkit. The servo and the ULN2003 board each "
         "get their own + and – wires from J1. C6 470 µF at the servo, C1 100 µF at the ULN2003. "
         "Breadboard rails that are split in the middle are bridged."],
        [c("RESET,WATCHDOG"), "The program stopped for more than 2 s.",
         "Usually electrical noise from the motor or servo: C2 and C3 (100 nF) right at the PIC "
         "power pins, and short supply wires. Note what was happening and read the lines "
         "before it."],
        [c("RESET,MCLR") + " with nobody pressing SW1", "Noise on pin 1.",
         "R1 fitted, short wires around pin 1, PICkit unplugged."],
        ["Nothing lights at all", "No 5 V.", "The adapter. F1: a tripped PTC fuse is warm, so "
         "unplug for a minute. D1 the right way round (band towards the + rail)."],
    ])
    trouble("13.3 Display and keypad", [
        ["Backlight on, no text", "Contrast.", "Turn RV1 slowly from end to end."],
        ["A row of solid blocks", "The LCD was never set up.", "Check that the PIC runs (log). "
         "RS to pin 8, E to pin 9. Then press SW1."],
        ["Random characters", "A data line is wrong.", "D4–D7 to pins 27–30 in order; LCD pin 5 "
         "(RW) to the – rail."],
        ["Keys do nothing", "Keys only work in the PIN entry and the menu.", "Tap the carer card "
         "first. If keys still do nothing: rows to pins 19–22, columns to 34–37."],
        ["The wrong digit appears", "Rows or columns swapped.", "Keypad pin 1 is on the left with "
         "the keys facing you; row 1 holds the keys 1 2 3 A."],
    ])
    trouble("13.4 Cards and the RFID reader", [
        [c("RFID,FF") + " at start-up", "The reader doesn't answer; its data line reads 1.",
         "Common ground between the reader and the PIC. Header pins soldered to the reader "
         "board. 3.2–3.4 V on reader pin 8 (3.3V) and pin 7 (RST)."],
        [c("RFID,00"), "The reader doesn't answer; its data line reads 0.",
         "Reader pin 4 (MISO) to U1 pin 5. SCK and MOSI not crossed: reader pin 2 to U1 pin 14, "
         "pin 3 to pin 13. In each divider, 2.2 kΩ on the PIC side and 3.3 kΩ to the – rail; "
         "swapped, they give only 2 V. About 3 V on reader pin 1."],
        ["Another value, e.g. " + c("RFID,B2"), "A copy of the reader chip.", "Usually works; "
                                                                             "try a card."],
        ["A tap does nothing, although RFID shows 91 or 92", "The card type, or the screen is busy.",
         "Use a 13.56 MHz MIFARE card with a 4-byte ID (the kit's white card or blue tag). 125 kHz "
         "fobs and 7-byte-ID cards are ignored. Hold the card flat, 1–3 cm away, for a second. "
         "Cards are ignored while a message, the PIN entry or homing is on screen."],
        ["Still fails after a wiring fix", "The reader is only set up at start-up.", "Press SW1."],
        [lcdi("UNKNOWN CARD", ""), "The card isn't stored.", "Log in, send LU (or LC) and tap it."],
        [lcdi("SETUP: TAP THE", "CARER CARD") + " again", "No carer card left.",
         "X was sent, or the carer card was tapped after LU. Tap the card to use as the carer's."],
        [c("CARD,FULL"), "Four cards are stored.", "X removes them all; then add them again."],
    ])
    trouble("13.5 The PC link", [
        ["Nothing in the terminal", "Wrong port or settings, or the PIC's TX wire.",
         "Device Manager, Ports shows the adapter's COM number. 9600 8N1. Adapter RXD to U1 pin "
         "25, adapter GND to the – rail. Press SW1 to see the start-up lines."],
        ["Garbled text", "Baud rate.", "9600 baud, 8 data bits, no parity, 1 stop bit."],
        ["What you type doesn't show", "Normal: the PIC doesn't echo.",
         "PuTTY: Terminal, Local echo and Local line editing set to Force on."],
        ["No reply after Enter", "The PIC isn't receiving.",
         "Adapter TXD to U1 pin 26 (not 25). Flow control None. Only one program has the port "
         "open. Loopback test: join the adapter's TXD and RXD, type, and the text should come "
         "back."],
        [c("ERR"), "The format.", "Exact form: %s (10 characters), %s, %s, %s."
         % (c("T,143000,4"), c("D,0930"), c("N,3"), c("P,4821"))],
        [c("DENIED"), "No carer session.", "Log in on the board first; the session closes 60 s "
                                           "after the last key."],
    ])
    trouble("13.6 Carousel and home sensor", [
        [lcdi("HOME NOT FOUND", "CHECK SENSOR") + " (" + c("FAULT,HOME") + ")",
         "The switch didn't close within one turn (about 8 s).",
         "Press SW3 by hand during HOMING...: the motor must stop. COM to pin 38 and NO to the – "
         "rail (not NC). The tab reaches the lever."],
        ["Homing ends at once, away from home", "Pin 38 reads 0 V all the time.",
         "The switch is wired to NC, stuck pressed, or pin 38 touches ground. With the switch "
         "released, pin 38 should read about 5 V."],
        ["The motor hums or shakes but doesn't turn", "Coil order, load or supply.",
         "IN1–IN4 to pins 15–18 in order. Motor plug fully in. The mechanism turns freely. 5 V "
         "at the ULN2003 board."],
        ["The motor doesn't move and the driver LEDs stay dark", "No power or signal at the driver.",
         "U3 + and – wires from J1; common ground with the PIC."],
        ["The compartments drift off the hole", "The carousel slipped or was turned by hand.",
         "A refill re-homes it. Check the coupling between the motor and the carousel."],
        ["It turns the wrong way", "The mechanism.", "Swap IN1 with IN4 and IN2 with IN3."],
    ])
    trouble("13.7 Lid and servo", [
        ["The servo doesn't move", "Signal or power.",
         "R6 220 Ω from pin 23 to the orange wire; red to +5 V and brown to the – rail, on their "
         "own wires from J1. The servo only moves for 1 s after each command."],
        ["It doesn't reach the latch position", "The pulse widths.",
         "Adjust SRV_LOCK and SRV_UNLOCK, rebuild and program again (section 6)."],
        ["The board restarts or the LCD flickers when it moves", "Supply dip.",
         "C6 470 µF at the servo, its own supply wires, the 2 A adapter. The log shows "
         "%s." % c("RESET,BROWNOUT")],
        ["The lid can be pulled open while locked", "The servo rests 1 s after moving.",
         "Latch shape (section 6)."],
        ["The lid locked while it was still open", "The session ended (D or 60 s).",
         "There is no lid switch: shut the lid before D. Log in and press 1 to free it."],
        [lcdi("TAMPER ALARM", "LID FORCED OPEN") + " or " + lcdi("CLOSE THE LID", "THEN PRESS 2"),
         "U1 pin 7 isn't tied to ground.", "Wire pin 7 to the – rail, then press SW1."],
    ])
    trouble("13.8 Doses and the IR sensor", [
        [lcdi("TAP YOUR CARD", "FOR YOUR PILLS") + " never appears", "A condition isn't met.",
         "The carousel is homed and loaded (not REFILL NEEDED). Today's dose wasn't given "
         "already. The clock is set (not SET THE CLOCK) and right: send S to see the time and "
         "dose time. No fault screen."],
        [lcdi("SEE YOUR CARER", "DOSE PROBLEM") + " after a dose (" + c("FAULT,EMPTY") + ")",
         "No pill crossed the beam.",
         "Compartment empty or pills stuck. U4's LED lights with a pill in front of it. U4 OUT "
         "to pin 6, VCC to +5 V. The potentiometer setting. Log in and press D to clear."],
        [lcdi("SEE YOUR CARER", "DOSE PROBLEM") + " at start-up (" + c("FAULT,RESET") + ")",
         "Power was cut while the carousel turned.",
         "Log in, check the compartments and press 2 to re-home. Until a refill, every start "
         "shows this fault again."],
        ["COUNTED fewer than expected", "Pills fell together, or one stuck.",
         "A chute narrow enough for single file; the sensor close under the hole; the "
         "potentiometer."],
        ["COUNTED more than expected", "A pill bounced, or the sensor sees the wall.",
         "Turn the potentiometer back; a matt black far wall."],
        [lcdi("NOT YET", "NEXT DOSE 08:00") + " or " + lcdi("DOSE ALREADY", "TAKEN TODAY"),
         "Normal.", "One dose a day, from the dose time until 30 minutes after it."],
    ])
    trouble("13.9 Alerts, temperature and the clock", [
        ["The red LED stays on", "An alert is open.", "The log says which (HELP, MISSED, "
         "FAULT, HEAT, COLD, TEMP,ERR). A carer login clears it."],
        [c("TEMP,ERR") + " (" + c("T --C") + ")", "The DHT11 doesn't answer.",
         "Grille towards you, pins 1–4 from the left: 1 to +5 V, 2 (DATA) to U1 pin 2, 3 "
         "unused, 4 to GND. R13 10 kΩ from pin 2 to +5 V (a 3-pin module has it built in: its "
         "S pin goes to U1 pin 2). The board must run the DHT11 build: %s, not the simulation "
         "build." % c("hex/carecarousel_c.hex")],
        ["The temperature reads a few degrees high", "The DHT11 sits near a warm part.",
         "Keep it away from U6 and the motor driver. It is only accurate to about 2 °C."],
        [lcdi("SET THE CLOCK", "FROM THE PC"), "Normal after every start: no clock chip.",
         "Send %s. No dose is given until you do." % c("T,hhmmss,d")],
        ["The clock is a few minutes off", "The internal oscillator drifts (up to about 15 "
                                           "minutes a day).",
         "Send %s again; once a day is enough." % c("T,hhmmss,d")],
    ])

    # 14
    a("<h2>14. Limits of this prototype</h2>")
    a("<ul><li>It is a coursework prototype, not a medical device.</li>"
      "<li>No clock chip: after every start, no dose is given until the PC sends %s, and the "
      "clock can drift by up to about 15 minutes a day, so it must be set again daily. A "
      "restart never gives a second dose on the same day.</li>"
      "<li>The dose window must end before midnight: use a dose time of 23:29 or earlier. A "
      "later time makes the next day's dose come out as already handled.</li>"
      "<li>No lid switch: no tamper alarm, the lid can lock while open, and the carousel can "
      "turn with the lid open.</li>"
      "<li>“CARER INFORMED” means the PC log, the red LED and the hum; nothing is sent "
      "anywhere else.</li>"
      "<li>The user's card, the PIN, the dose time and the pill count can only be set from the "
      "PC.</li>"
      "<li>One dose a day, 7 compartments, 1–9 pills per dose and up to 4 cards.</li>"
      "<li>The IR sensor counts pills that pass one at a time. It can't see a pill stuck in a "
      "compartment.</li></ul>" % c("T,hhmmss,d"))
    return "\n".join(h)


def main():
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    out = pathlib.Path(sys.argv[1])
    doc = ('<!DOCTYPE html>\n<html lang="en"><head><meta charset="utf-8">'
           "<title>CareCarousel: operating and troubleshooting guide</title>"
           "<style>%s</style></head><body>%s</body></html>" % (CSS, page()))
    out.write_text(doc, encoding="utf-8")
    if len(sys.argv) == 3:
        pdf = pathlib.Path(sys.argv[2]).resolve()
        browser = None
        for name in ("chrome", "google-chrome", "chromium", "msedge"):
            browser = shutil.which(name)
            if browser:
                break
        for cand in (r"C:\Program Files\Google\Chrome\Application\chrome.exe",
                     r"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
                     r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
                     r"C:\Program Files\Microsoft\Edge\Application\msedge.exe"):
            if not browser and pathlib.Path(cand).exists():
                browser = cand
        if not browser:
            sys.exit("Chrome or Edge not found: open %s and print it to PDF by hand." % out)
        subprocess.run([browser, "--headless=new", "--disable-gpu", "--no-pdf-header-footer",
                        "--print-to-pdf=%s" % pdf, out.resolve().as_uri()],
                       check=True, timeout=180, capture_output=True)
        print("wrote", pdf)


if __name__ == "__main__":
    main()
