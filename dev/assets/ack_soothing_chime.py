#!/usr/bin/env python3
"""Synthesis source for the tap acknowledgement chime.

🔴 THIS FILE EXISTS BECAUSE THE ORIGINAL ACK CLIP DID NOT. It lived only in the
camera's /tmp, was never committed, and the first self-reboot destroyed it — an
artefact the button depends on, held in exactly one volatile place. Keep the source
committed beside the wav so the clip can always be rebuilt rather than rediscovered.

Run:  python3 ack_soothing_chime.py     (writes chime16.wav, then ack_soothing.wav)

🔴 THIS FILE IS THE SINGLE SOURCE OF TRUTH FOR THE CLIP. Edit it here; do not regenerate
from a scratch copy elsewhere and paste the result over it. That happened once
(2026-08-10): a volume tweak arrived as a whole-file replacement generated from someone's
own working copy, and it silently dropped this docstring and the A-law conversion below —
re-opening the "produces a 16-bit wav the camera cannot play" trap that the conversion had
just closed. Nobody was careless; **the person regenerating starts from their own copy, so
the improvement is the thing that quietly goes.**

  * VOLUME change  -> edit `buf*=` here, rebuild, redeploy. One number.
  * MELODY change  -> start from THIS file, not a scratch copy, and keep the length.

After any change, verify the rebuilt file matches what you deploy BYTE FOR BYTE. A source
that produces something merely *similar* looks like it closes the "clip can never vanish"
gap and does not.

AMPLITUDE IS EAR-SET, and only an ear can set it. History, because the trajectory is more
useful than the current value: 0.62 "too loud" -> 0.28 "still too loud" -> 0.10.
Two rejections in the same direction earn a decisive step rather than another halving —
converging from above one cautious notch at a time spends someone's patience, and the
person spending it is the one who has to listen each time.
Change this number freely; it is the one parameter with no correct value derivable from
first principles.

⚠️ DO NOT change the LENGTH while iterating volume. The 0.400 s duration is what keeps the
device-hold at ~1.68 s and therefore clear of the ~2.5 s mic-open window. Amplitude is
free; duration is load-bearing, and a "quick tweak" that shortens or lengthens the clip
silently moves the ack back toward colliding with the prompt.

MEASURED on the 57.x camera, 2026-08-10, three runs: this 0.400 s clip holds the ALSA
device 1.67 / 1.70 / 1.68 s. That clears the ~2.5 s RTSP capture warm-up, so the ack
finishes well before the mic opens and cannot collide with the "Yes?" prompt.
For comparison the previous 0.170 s blip held it 1.42 s.
"""
import numpy as np, subprocess, wave
sr = 8000
def note(freq, dur, partials):
    n=int(sr*dur); t=np.arange(n)/sr; y=np.zeros(n)
    for mult,amp,tdecay in partials:
        y += amp*np.sin(2*np.pi*freq*mult*t)*np.exp(-t/tdecay)
    a=int(sr*0.006); env=np.ones(n)
    env[:a]=0.5*(1-np.cos(np.pi*np.arange(a)/a))   # 6ms soft attack, no click
    return y*env
# soft glockenspiel/music-box partials (highs decay faster = bell shimmer)
P=[(1.0,1.0,0.22),(2.0,0.40,0.14),(3.0,0.13,0.09),(4.2,0.05,0.06)]
notes=[(523.25,0.00),(659.25,0.075),(783.99,0.15)]   # C5-E5-G5 gentle ascend
total=int(sr*0.40); buf=np.zeros(total)
for f,onset in notes:
    seg=note(f,0.26,P); s=int(sr*onset); e=min(s+len(seg),total); buf[s:e]+=seg[:e-s]
buf/=np.max(np.abs(buf)); buf*=0.10   # ear-set: 0.62 and 0.28 were both TOO LOUD
pcm=(buf*32767).astype('<i2')
with wave.open('chime16.wav','wb') as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr); w.writeframes(pcm.tobytes())
print('dur', round(len(buf)/sr,3),'s')

# 🔑 THE CONVERSION IS PART OF THE SOURCE, not a remembered step. The camera plays
#    G.711 A-law 8 kHz mono with the vendor's chunk shape (`data` at offset 58); a
#    16-bit wav is NOT interchangeable with it. Leaving this out would mean the file
#    reproduces something that looks right and does not play right — which is the
#    same "exists but not usable" trap as a dangling busybox symlink.
subprocess.run(["ffmpeg", "-v", "error", "-i", "chime16.wav",
                "-ar", "8000", "-ac", "1", "-c:a", "pcm_alaw",
                "-fflags", "+bitexact", "-y", "ack_soothing.wav"], check=True)
out = open("ack_soothing.wav", "rb").read()
print("alaw bytes", len(out), "| data@", out.find(b"data") + 8,
      "| expect", int(sr * 0.40) + 58, "and 58")
