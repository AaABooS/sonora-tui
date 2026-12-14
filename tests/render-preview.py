"""Render the synthetic smoke test's terminal snapshot to PNG."""
from pathlib import Path
import json
from PIL import Image, ImageDraw, ImageFont

root = Path(__file__).resolve().parents[1]
items = json.loads((root / "docs/demo-frame.json").read_text(encoding="utf-8"))
import math
import random
import subprocess
import sys



def album(size):
    """Create a synthetic high-resolution test cover and round-trip through Sixel."""
    rng = random.Random(37)
    art = Image.new("RGB",(640,640))
    pen = ImageDraw.Draw(art)
    for y in range(640):
        t = min(y/440,1)
        pen.line((0,y,640,y),fill=(int(5+242*t**3),int(35+145*t),int(51+75*t)))
    for _ in range(460):
        x,y = rng.randrange(640),rng.randrange(295)
        pen.point((x,y),fill=rng.choice(["#d5e8d8","#8eb8b6","#478b94"]))
    pen.ellipse((216,158,424,366),fill="#ffdc8d")
    for layer in range(6):
        ridge = []
        for x in range(641):
            y = 316+layer*39+34*math.sin(x/71+layer*2)+15*math.cos(x/36+layer)
            y += 6*math.cos(x/12+layer*4)+rng.uniform(-3,3)
            ridge.append((x,y))
        color = ["#bc805d","#946258","#674e50","#2a4850","#123844","#05232e"][layer]
        pen.polygon(ridge+[(640,640),(0,640)],fill=color)
        if layer >= 3:
            for x,y in ridge[::3]:
                h = rng.randrange(6,12*layer)
                for k in range(4):
                    w = h*(k+1)/28
                    bottom = y-h*(3-k)/5
                    pen.polygon([(x-w,bottom),(x,y-h+k*h/5),(x+w,bottom)],fill=color)
    for y,text,pt in [(52,"N O V A   C O A S T",19),(96,"NIGHT DRIVE",52)]:
        pen.text((320,y),text,anchor="mm",font=ImageFont.truetype("consolab.ttf",pt),fill="#fff1cd")
    encode = ("import artwork,sys; sys.stdout.write(artwork.sixel_payload("
              "sys.stdin.buffer.read(),int(sys.argv[1])))")
    prefix = ["wsl","-d","Ubuntu","--"] if sys.platform=="win32" else []
    data = subprocess.check_output(prefix+["python3","-c",encode,str(size)],
                                   cwd=root/"linux",input=art.tobytes())
    png = subprocess.check_output(prefix+["sixel2png"],input=data)
    from io import BytesIO
    return Image.open(BytesIO(png)).crop((0,0,size,size))


font = ImageFont.truetype("consola.ttf", 17)
bold = ImageFont.truetype("consolab.ttf", 17)
cell = round(font.getlength("M"))
line_height = cell * 2
width, height = cell * 112 + 80, line_height * (1 + max(item[0] for item in items)) + 100
picture = Image.new("RGB", (width,height), "#001d25")
draw = ImageDraw.Draw(picture)
draw.rounded_rectangle((18,18,width-18,height-18), radius=20, fill="#002b36", outline="#31525a", width=1)
draw.line((19,65,width-19,65),fill="#234751")
for i, swatch in enumerate(("#fb7185","#fbbf24","#4ade80")):
    draw.ellipse((34+i*22,35,46+i*22,47), fill=swatch)
draw.text((width//2,40),"SONORA   /   TERMINAL MUSIC PLAYER",anchor="mm",font=bold,fill="#93a1a1")
colors={1:"#00afaf",2:"#d7af00",3:"#93a1a1",4:"#d5e1dd",5:"#ffffff"}
for row,col,value,kind in items:
    x,y=40+col*cell,74+row*line_height
    if kind == "cover":
        if row == 4:
            picture.paste(album(len(value)*cell),(x,y))
        continue
    if kind==5:
        end = 66 if row>=4 else len(value)
        draw.rectangle((x,y,x+end*cell,y+line_height),fill="#005f87")
    for index,char in enumerate(value):
        if char in ("🔁","🔀"):
            draw.text((x+index*cell,y),char,font=ImageFont.truetype("seguisym.ttf",15),fill=colors[kind])
            x += cell
            continue
        if char in "▁▂▃▄▅▆▇█":
            fraction = ("▁▂▃▄▅▆▇█".index(char) + 1) / 8
            start = y + line_height - round(line_height * fraction)
            draw.rectangle((x+index*cell,start,x+(index+1)*cell-1,y+19),fill=colors[kind])
        elif char == "━":
            draw.rectangle((x+index*cell,y+11,x+(index+1)*cell-1,y+13),fill=colors[kind])
        elif char in "─│╭╮╰╯├┤┼":
            left = x + index * cell
            cx,cy = left + cell//2, y + 11
            if char in "─╮╯┤┼":
                draw.line((left,cy,cx,cy),fill=colors[kind])
            if char in "─╭╰├┼":
                draw.line((cx,cy,left+cell-1,cy),fill=colors[kind])
            if char in "│╰╯├┤┼":
                draw.line((cx,y,cx,cy),fill=colors[kind])
            if char in "│╭╮├┤┼":
                draw.line((cx,cy,cx,y+line_height-1),fill=colors[kind])
        elif char!=" ":
            draw.text((x+index*cell,y+1),char,font=bold if kind in (1,5) else font,fill=colors[kind])
picture.save(root/"docs/terminal-preview.png",optimize=True)
