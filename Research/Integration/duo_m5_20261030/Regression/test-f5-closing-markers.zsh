#!/bin/zsh
# Replay the unmarked control, two labelled cold boots and two aperture cold boots.
set -euo pipefail
reg=${0:a:h}
control=${1:?Expected archived unmarked round-1}
runs=${2:?Expected closing-marker runs directory}
reader=${3:?Expected F5AnimationFrames executable}
out=${4:?Expected a new output directory}
mkdir "$out"
node "$reg/f5-closing-markers.mjs" "$control" "$reader" "$out/control"
for run in paired-ref1 paired-ref2 hole-ref1 hole-ref2; do
    node "$reg/f5-closing-markers.mjs" "$runs/watch-recording-$run-B/round-1" "$reader" "$out/$run"
done
jq -es 'map(.boot) | all(.[]; type=="string" and length==36) and (unique|length)==5' "$out"/*/aligned.json >/dev/null
jq -e '.hash=="b082e81a8b03ccf5a5646756db44f4a3dab775e1290e3a448cce6d4d1e1b63c9" and
    ([.movie[]|select(.pts>=15.233333 and .pts<=15.435)|.tick]==[range(7)|122]) and
    all(.movie[]; [.holdFixed,.holdMoving,.mirrorFixed,.mirrorMoving]==[null,null,null,null])' "$out/control/aligned.json" >/dev/null
for run in paired-ref1 paired-ref2; do
    jq -e '.hash=="9468941f4220fc68320015ff655e83d6387ea65daa19aa37fee31f06e6a6dd04" and
        all(.movie[]; ((.holdFixed!=null)==(.holdMoving!=null)) and ((.mirrorFixed!=null)==(.mirrorMoving!=null)))' "$out/$run/aligned.json" >/dev/null
done
jq -e '[.movie[]|select(.pts>=16.366667 and .pts<=16.6)] as $p |
    ($p|length)==8 and all($p[];.tick==122) and
    all($p[:6][];.mirrorMoving and (.holdMoving==null)) and
    ($p[6]|.holdMoving and .mirrorMoving) and ($p[7]|.holdMoving and (.mirrorMoving==null)) and
    ([.movie[]|select(.pts>=16.8 and .pts<=16.9)] |
        length==4 and all(.[];.tick==122 and .holdMoving and (.mirrorMoving==null)) and
        (map(.holdMoving.minX)|unique|length)==4) and
    any(.captures[];.display==1 and .tick==122 and .holdMoving and (.mirrorMoving==null) and .pts[0]<16.9 and .pts[1]>16.9)' "$out/paired-ref1/aligned.json" >/dev/null
jq -e '[.movie[]|select(.pts>=16.233333 and .pts<=16.666667)] as $p |
    ($p|length)==14 and all($p[];.tick==122) and all($p[:2][];.mirrorMoving and (.holdMoving==null)) and
    ($p[2:]|all(.[];.holdMoving and .mirrorMoving) and (map(.mirrorMoving.minX)|unique|length)==1 and
        (map(.holdMoving.minX)|unique|length)>4) and
    any(.captures[];.display==1 and .tick==125 and .holdMoving and (.mirrorMoving==null) and .pts[0]<17.0 and .pts[1]>17.0)' "$out/paired-ref2/aligned.json" >/dev/null
for run in hole-ref1 hole-ref2; do
    jq -e '.hash=="c013c9da7b124469ad2da0538be4afa660d1343d9d697817d6b0ebb7b1384dac" and
        any(.movie[];.holdFixed and .holdMoving and
            (.apertureEdges | .[0][2]>50 and (.[1]|max)<5 and (.[2]|max)<5 and .[3][2]>50))' "$out/$run/aligned.json" >/dev/null
done
print 'Verified the original seven frames, both marked handoffs and both aperture controls.'
