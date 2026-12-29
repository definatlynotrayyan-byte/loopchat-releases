"""Render LoopChat's original geometric logo without external assets."""
from pathlib import Path
from PIL import Image, ImageDraw

resources = Path(__file__).resolve().parents[1] / 'app/windows/runner/resources'
# A rounded chat bubble surrounding a continuous loop; all artwork is local.
svg = '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256">
<rect width="256" height="256" rx="56" fill="#080d14"/>
<path d="M64 54 H192 Q212 54 212 74 V166 Q212 186 192 186
H108 L64 212 V186 Q44 186 44 166 V74 Q44 54 64 54 Z"
fill="none" stroke="#69efbf" stroke-width="10" stroke-linejoin="round"/>
<path d="M128 120 C104 96 74 86 74 120 C74 154 104 144 128 120
C152 96 182 86 182 120 C182 154 152 144 128 120 Z"
fill="none" stroke="#69efbf" stroke-width="12" stroke-linecap="round"/>
</svg>'''
(resources / 'loopchat_icon.svg').write_text(svg, encoding='utf-8')

# Supersampled rendering of the same vector geometry for the Win32 ICO.
scale = 4
im = Image.new('RGBA', (256 * scale, 256 * scale))
d = ImageDraw.Draw(im)
def coords(points):
    return [(round(x * scale), round(y * scale)) for x, y in points]
mint = '#69efbf'
d.rounded_rectangle((0, 0, 256*scale-1, 256*scale-1), 56*scale, fill='#080d14')
d.rounded_rectangle((44*scale,54*scale,212*scale,186*scale),20*scale,
                    outline=mint,width=10*scale)
d.polygon(coords([(64,178),(64,212),(120,178)]),fill=mint)
d.polygon(coords([(74,176),(74,194),(104,176)]),fill='#080d14')
def bezier(a,b,c,e):
    return [((1-t)**3*a[0]+3*(1-t)**2*t*b[0]+3*(1-t)*t*t*c[0]+t**3*e[0],
             (1-t)**3*a[1]+3*(1-t)**2*t*b[1]+3*(1-t)*t*t*c[1]+t**3*e[1])
            for t in (i/100 for i in range(101))]
points = []
for segment in [((128,120),(104,96),(74,86),(74,120)),
                ((74,120),(74,154),(104,144),(128,120)),
                ((128,120),(152,96),(182,86),(182,120)),
                ((182,120),(182,154),(152,144),(128,120))]:
    points.extend(bezier(*segment))
d.line(coords(points),fill=mint,width=12*scale,joint='curve')
im = im.resize((256,256),Image.Resampling.LANCZOS)
im.save(resources / 'app_icon.ico', sizes=[(16,16),(24,24),(32,32),(48,48),(64,64),(128,128),(256,256)])
print('Created LoopChat SVG and multi-resolution Windows icon.')
android = resources.parents[2] / 'android/app/src/main/res'
for density, pixels in [('mdpi',48),('hdpi',72),('xhdpi',96),('xxhdpi',144),('xxxhdpi',192)]:
    target = android / f'mipmap-{density}' / 'ic_launcher.png'
    im.resize((pixels,pixels),Image.Resampling.LANCZOS).save(target)
print('Created matching Android launcher icons.')
