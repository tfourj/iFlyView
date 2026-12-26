"""Draws the iFlyView outline and writes the icon and in-app glyph."""
import os, cairosvg
from PIL import Image
from shapely.geometry import Polygon, LineString
from shapely.affinity import scale
from shapely.ops import unary_union
from svgpathtools import parse_path
def poly(d):
    p=parse_path(d);return Polygon([(z.real,z.imag) for s in p for z in (s.point(t/40) for t in range(40))])
body=poly("M300 434 C440 418 584 418 724 434 C814 445 862 496 862 574 C862 660 806 712 716 716 C668 718 640 722 604 734 C544 754 480 754 420 734 C384 722 356 718 308 716 C218 712 162 660 162 574 C162 496 210 445 300 434 Z")
pad=poly("M322 470 V402 C322 344 356 316 412 311 C478 306 546 306 612 311 C668 316 702 344 702 402 V470 Z")
ants=[LineString([(148,314),(250,484)]).buffer(40),LineString([(876,314),(774,484)]).buffer(40)]
u=unary_union([body,pad,*ants])
u=u.buffer(34).buffer(-54).buffer(20)   # round every corner, inner and outer
u=scale(u,.95,.95,origin=(512,512))
x0,y0,x1,y1=u.bounds;dx,dy=512-(x0+x1)/2,512-(y0+y1)/2
pts=[(x+dx,y+dy) for x,y in u.simplify(.15).exterior.coords[:-1]]
d='M'+' L'.join(f'{x:.1f} {y:.1f}' for x,y in pts)+' Z'
path=lambda w:f'<path d="{d}" fill="none" stroke="#fff" stroke-width="{w}" stroke-linejoin="round"/>'
open('icon.svg','w').write(f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><rect width="1024" height="1024" fill="#000"/>{path(26)}</svg>\n')
w,h=x1-x0+30,y1-y0+30
open('glyph.svg','w').write(f'<svg xmlns="http://www.w3.org/2000/svg" width="240" height="{240*h/w:.1f}" viewBox="{512-w/2:.1f} {512-h/2:.1f} {w:.1f} {h:.1f}">{path(12)}</svg>\n')
cairosvg.svg2png(url='icon.svg',write_to='/tmp/i.png',output_width=1024)
Image.open('/tmp/i.png').convert('RGB').save('icon-1024.png')
