#!/usr/bin/env python3
"""Generate Koyomi minimalist Japanese icon assets.

Design language: washi paper, indigo moon phase, fine calendar lines,
and one vermilion seal mark. No third-party logo or emoji.
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parent
WASHI = (244, 239, 230, 255)
INDIGO = (31, 58, 95, 255)
INK = (38, 42, 48, 255)
VERMILION = (190, 58, 43, 255)
CREAM = (250, 247, 240, 255)
LINE = (31, 58, 95, 150)

def canvas(w,h,color=(0,0,0,0)):
    return Image.new('RGBA',(w,h),color)

def draw_moon(draw,cx,cy,r,bg=WASHI):
    draw.ellipse([cx-r,cy-r,cx+r,cy+r],fill=INDIGO)
    # Crescent cut in the background colour.
    draw.ellipse([cx-r*0.18,cy-r*0.92,cx+r*1.28,cy+r*0.92],fill=bg)
    # One fine orbit/calendar ring.
    draw.ellipse([cx-r*1.18,cy-r*1.18,cx+r*1.18,cy+r*1.18],outline=(31,58,95,120),width=max(2,int(r*0.025)))

def draw_calendar_lines(draw,x,y,w,gap=34,rows=3):
    for i in range(rows):
        yy=y+i*gap
        draw.line([x,yy,x+w,yy],fill=LINE,width=max(2,int(gap*0.07)))
        for j in range(1,7):
            xx=x+w*j/7
            draw.line([xx,yy-gap*0.22,xx,yy+gap*0.22],fill=(31,58,95,90),width=max(1,int(gap*0.045)))

def draw_seal(draw,x,y,size):
    draw.rounded_rectangle([x,y,x+size,y+size],radius=size*0.12,fill=VERMILION)
    # Abstract vertical stroke, like a restrained seal mark.
    # Abstract day/calendar glyph: an outlined day cell with one horizon line.
    draw.rounded_rectangle([x+size*0.28,y+size*0.24,x+size*0.72,y+size*0.76],radius=size*0.05,outline=CREAM,width=max(3,int(size*0.075)))
    draw.line([x+size*0.28,y+size*0.5,x+size*0.72,y+size*0.5],fill=CREAM,width=max(3,int(size*0.065)))

def square(size=1024):
    scale=4
    im=canvas(size*scale,size*scale,WASHI)
    d=ImageDraw.Draw(im,'RGBA')
    s=scale
    # Subtle washi vertical fibres.
    for x in range(80,1024,96):
        d.line([x*s,0,x*s,1024*s],fill=(31,58,95,8),width=2*s)
    draw_moon(d,455*s,405*s,255*s)
    draw_calendar_lines(d,205*s,735*s,500*s,gap=58*s,rows=3)
    draw_seal(d,735*s,735*s,118*s)
    return im.resize((size,size),Image.LANCZOS)

def wide(w=1920,h=720,with_text=True):
    scale=2
    im=canvas(w*scale,h*scale,WASHI)
    d=ImageDraw.Draw(im,'RGBA')
    s=scale
    for x in range(0,w,128):
        d.line([x*s,0,x*s,h*s],fill=(31,58,95,8),width=2*s)
    draw_moon(d,int(w*0.30)*s,int(h*0.46)*s,int(h*0.30)*s)
    draw_calendar_lines(d,int(w*0.18)*s,int(h*0.82)*s,int(w*0.28)*s,gap=int(h*0.065)*s,rows=2)
    draw_seal(d,int(w*0.86)*s,int(h*0.70)*s,int(h*0.16)*s)
    if with_text:
        font_paths=['/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf','/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf']
        font=None
        for fp in font_paths:
            try:
                font=ImageFont.truetype(fp,int(h*0.20)*s); break
            except Exception: pass
        if font:
            d.text((int(w*0.55)*s,int(h*0.34)*s),'Koyomi',font=font,fill=INK,anchor='lm')
            small=ImageFont.truetype(font_paths[1],int(h*0.055)*s)
            d.text((int(w*0.555)*s,int(h*0.55)*s),'INTERNET ARCHIVE',font=small,fill=(31,58,95,210),anchor='lm')
    return im.resize((w,h),Image.LANCZOS)

def tv_layer(kind,w=800,h=480):
    scale=3
    if kind=='back':
        im=canvas(w*scale,h*scale,WASHI)
        d=ImageDraw.Draw(im,'RGBA')
        for x in range(0,w,64):
            d.line([x*scale,0,x*scale,h*scale],fill=(31,58,95,16),width=2*scale)
    elif kind=='middle':
        im=canvas(w*scale,h*scale)
        d=ImageDraw.Draw(im,'RGBA')
        # Transparent crescent cut is approximated by leaving the indigo disc
        # with a cream crescent; tvOS composites it over the washi back layer.
        draw_moon(d,int(w*0.42)*scale,int(h*0.44)*scale,int(h*0.31)*scale)
        draw_calendar_lines(d,int(w*0.22)*scale,int(h*0.80)*scale,int(w*0.42)*scale,gap=int(h*0.08)*scale,rows=2)
    else:
        im=canvas(w*scale,h*scale)
        d=ImageDraw.Draw(im,'RGBA')
        draw_seal(d,int(w*0.74)*scale,int(h*0.68)*scale,int(h*0.20)*scale)
    return im.resize((w,h),Image.LANCZOS)

def save(im,path):
    path.parent.mkdir(parents=True,exist_ok=True)
    im.save(path)
    print(path.relative_to(REPO),im.size)

if __name__=='__main__':
    icon=square(1024)
    save(icon,ROOT/'preview-square-1024.png')
    save(icon,REPO/'docs/assets/koyomi-icon-square.png')
    appicon=REPO/'Koyomi/Assets.xcassets/AppIcon.appiconset'
    sizes=[40,58,60,80,87,120,180,76,152,167,1024]
    for size in sizes:
        save(icon.resize((size,size),Image.LANCZOS),appicon/f'Icon-{size}.png')
    save(wide(1920,720),ROOT/'tvOS/top-shelf-1920x720.png')
    save(wide(3840,1440),ROOT/'tvOS/top-shelf-3840x1440.png')
    save(wide(1600,600),ROOT/'preview-wide-1600x600.png')
    save(wide(1600,600),REPO/'docs/assets/koyomi-icon-wide.png')
    for kind in ['back','middle','front']:
        save(tv_layer(kind,400,240),ROOT/f'tvOS/layer-{kind}-400x240.png')
        save(tv_layer(kind,800,480),ROOT/f'tvOS/layer-{kind}-800x480.png')
