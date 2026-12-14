"""Render the synthetic smoke test's terminal snapshot to PNG."""
from pathlib import Path
import json
from PIL import Image, ImageDraw, ImageFont

root = Path(__file__).resolve().parents[1]
items = json.loads((root / "docs/demo-frame.json").read_text(encoding="utf-8"))
font = ImageFont.truetype("consola.ttf", 17)
bold = ImageFont.truetype("consolab.ttf", 17)
cell = round(font.getlength("M"))
line_height = cell * 2
width, height = cell * 112 + 80, line_height * (1 + max(item[0] for item in items)) + 100
picture = Image.new("RGB", (width,height), "#0e1524")
draw = ImageDraw.Draw(picture)
draw.rounded_rectangle((18,18,width-18,height-18), radius=20, fill="#131c2c", outline="#334155", width=1)
draw.line((19,65,width-19,65),fill="#2b384e")
for i, swatch in enumerate(("#fb7185","#fbbf24","#4ade80")):
    draw.ellipse((34+i*22,35,46+i*22,47), fill=swatch)
draw.text((width//2,40),"SONORA   /   TERMINAL MUSIC PLAYER",anchor="mm",font=bold,fill="#9eabc3")
colors={1:"#7dd3fc",2:"#d8b4fe",3:"#8797af",4:"#e1e9fa",5:"#ffffff"}
for row,col,value,kind in items:
    x,y=40+col*cell,74+row*line_height
    if kind == "cover":
        for index, (upper, lower) in enumerate(value):
            draw.rectangle((x+index*cell,y,x+(index+1)*cell-1,y+line_height//2-1),fill=tuple(upper))
            draw.rectangle((x+index*cell,y+line_height//2,x+(index+1)*cell-1,y+line_height-1),fill=tuple(lower))
        continue
    if kind==5:
        end = 66 if row>=4 else len(value)
        draw.rectangle((x,y,x+end*cell,y+line_height),fill="#23445f")
    for index,char in enumerate(value):
        if char in "▁▂▃▄▅▆▇█":
            fraction = ("▁▂▃▄▅▆▇█".index(char) + 1) / 8
            start = y + 20 - round(17 * fraction)
            draw.rectangle((x+index*cell,start,x+(index+1)*cell-1,y+19),fill=colors[kind])
        elif char == "━":
            draw.rectangle((x+index*cell,y+11,x+(index+1)*cell-1,y+13),fill=colors[kind])
        elif char!=" ":
            draw.text((x+index*cell,y+1),char,font=bold if kind in (1,5) else font,fill=colors[kind])
picture.save(root/"docs/terminal-preview.png",optimize=True)
