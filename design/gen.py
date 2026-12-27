"""Draws the iFlyView outline and writes the app icon's layer and the in-app glyph."""
from math import hypot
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
def edge(r):   # the outline moved out (r > 0) or in (r < 0)
    out=[]
    for i,(x,y) in enumerate(pts):
        (ax,ay),(bx,by)=pts[i-1],pts[(i+1)%len(pts)]
        n=hypot(bx-ax,by-ay);out.append((x+side*r*(by-ay)/n,y-side*r*(bx-ax)/n))
    return 'M'+' L'.join(f'{x:.2f} {y:.2f}' for x,y in out)+' Z'
side=1 if sum(a[0]*b[1]-b[0]*a[1] for a,b in zip(pts,pts[1:]+pts[:1]))>0 else -1
# Icon Composer leaves seams in strokes, so the icon gets a filled ring
open('../iFlyView/Resources/AppIcon.icon/Assets/Outline.svg','w').write(f'<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024"><path fill-rule="evenodd" d="{edge(13)} {edge(-13)}"/></svg>\n')
w,h=x1-x0+30,y1-y0+30
open('glyph.svg','w').write(f'<svg xmlns="http://www.w3.org/2000/svg" width="240" height="{240*h/w:.1f}" viewBox="{512-w/2:.1f} {512-h/2:.1f} {w:.1f} {h:.1f}">{path(12)}</svg>\n')
# the same outline as numbers, for the window that the video appears in
rows=[f'{x:.1f}, {y:.1f}' for x,y in pts]
rows=',\n        '.join(', '.join(rows[i:i+6]) for i in range(0,len(rows),6))
open('../iFlyView/UI/GogglesOutline.swift','w').write(f'''import CoreGraphics

/// The outline of the goggles. Written by design/gen.py, like the Goggles image.
enum GogglesOutline {{
    static let viewBox = CGRect(x: {512-w/2:.1f}, y: {512-h/2:.1f}, width: {w:.1f}, height: {h:.1f})
    static let lineWidth: CGFloat = 12
    /// x and y in turn.
    static let points: [CGFloat] = [
        {rows}
    ]
}}
''')
