#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# scripts/join_presets.py: preset files made like Premiere's exports (a tree, a root bin, a Presets bin, presets with
# their effects, one in a folder of its own) become one file whose objects have numbers of their own and whose
# references all resolve; the --import protocol of the file dialog answers "copy" or "error".
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
python3 -I - "$tmp" <<'EOF'
import sys
from pathlib import Path

def preset(name, effect, folder=None):
    objs = ['<Tree ObjectID="1" ClassID="t" Version="1"><RootBin ObjectRef="2"/></Tree>',
            '<BinTreeItem ObjectID="2" ClassID="b" Version="4"><Items Version="1"><Item Index="0" ObjectRef="3"/>'
            '</Items><TreeItemBase Version="4"><Name>Root</Name></TreeItemBase></BinTreeItem>']
    first = 6 if folder else 5
    objs.append('<BinTreeItem ObjectID="3" ClassID="b" Version="4"><Items Version="1"><Item Index="0" ObjectRef="%d"/>'
                '</Items><TreeItemBase Version="4"><Name>Presets</Name><Node Version="1"><Properties Version="1">'
                '<HandlerEffects.EffectItemTree.PresetsBin>1</HandlerEffects.EffectItemTree.PresetsBin></Properties>'
                '</Node><Data ObjectRef="4"/></TreeItemBase></BinTreeItem>' % (5 if folder else first))
    objs.append('<EffectBinItem ObjectID="4" ClassID="e" Version="1"><Flavor>1</Flavor></EffectBinItem>')
    if folder:
        objs.append('<BinTreeItem ObjectID="5" ClassID="b" Version="4"><Items Version="1"><Item Index="0" ObjectRef="6"/>'
                    '</Items><TreeItemBase Version="4"><Name>%s</Name></TreeItemBase></BinTreeItem>' % folder)
    objs.append('<TreeItem ObjectID="%d" ClassID="i" Version="3"><TreeItemBase Version="4"><Name>%s</Name>'
                '<Data ObjectRef="%d"/></TreeItemBase></TreeItem>' % (first, name, first + 1))
    objs.append('<FilterPresetItem ObjectID="%d" ClassID="f" Version="2"><FilterPresets Version="1">'
                '<FilterPreset Index="0" ObjectRef="%d"/></FilterPresets></FilterPresetItem>' % (first + 1, first + 2))
    objs.append('<FilterPreset ObjectID="%d" ClassID="p" Version="3"><FilterMatchName>%s</FilterMatchName>'
                '<Component ObjectRef="%d"/></FilterPreset>' % (first + 2, effect, first + 3))
    objs.append('<VideoFilterComponent ObjectID="%d" ClassID="c" Version="8"><MatchName>%s</MatchName>'
                '</VideoFilterComponent>' % (first + 3, effect))
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<PremiereData Version="3">\n\t<Tree ObjectRef="1"/>\n\t'
            + '\n\t'.join(objs) + '\n</PremiereData>\n')

d = Path(sys.argv[1])
(d / 'размытие.prfpset').write_text(preset('размытие', 'AE.S_Blur'), encoding='utf-8')
(d / 'shake.prfpset').write_text(preset('шейк', 'AE.S_Shake'), encoding='utf-8')
(d / 'zoom.prfpset').write_text(preset('Scale_V1', 'AE.ADBE Geometry2', folder='Gaming Subtitles'), encoding='utf-8')
(d / 'not-xml.prfpset').write_text('just text', encoding='utf-8')
(d / 'doctype.prfpset').write_text('<?xml version="1.0"?><!DOCTYPE x [<!ENTITY a "b">]><PremiereData/>',
                                   encoding='utf-8')
EOF

python3 -I scripts/join_presets.py "$tmp/all.prfpset" "$tmp/размытие.prfpset" "$tmp/shake.prfpset" "$tmp/zoom.prfpset" \
    | grep -q ': 3 presets$'
python3 -I - "$tmp/all.prfpset" <<'EOF'
import sys
import xml.etree.ElementTree as ET
root = ET.parse(sys.argv[1]).getroot()
ids = [e.get('ObjectID') for e in root if e.get('ObjectID')]
assert len(ids) == len(set(ids)), 'object numbers repeat'
refs = {e.get('ObjectRef') for e in root.iter() if e.get('ObjectRef')}
assert refs <= set(ids), 'references without objects: %s' % (refs - set(ids))
objs = {e.get('ObjectID'): e for e in root if e.get('ObjectID')}
presets_bin = objs['3']
items = presets_bin.findall('Items/Item')
assert [i.get('Index') for i in items] == ['0', '1', '2'], [i.get('Index') for i in items]
names = [objs[i.get('ObjectRef')].findtext('TreeItemBase/Name') for i in items]
assert names == ['размытие', 'шейк', 'Gaming Subtitles'], names
assert len(root.findall('Tree')) == 2 and len(root.findall('EffectBinItem')) == 1  # one tree, one Presets bin
matches = sorted(e.text for e in root.iter('MatchName'))
assert matches == ['AE.ADBE Geometry2', 'AE.S_Blur', 'AE.S_Shake'], matches
EOF

# the dialog's protocol: a job folder with the request, an answer in result
job="$tmp/job"
mkdir "$job"
printf '%s\0%s\0' "$tmp/размытие.prfpset" "$tmp/zoom.prfpset" > "$job/request"
PRNUX_JOIN_OUTPUT="$tmp/out" python3 -I scripts/join_presets.py --import "$job"
IFS=$'\t' read -r kind path < "$job/result"
[ "$kind" = copy ] && [ -f "$path" ] && [ "$(dirname "$path")" = "$tmp/out" ]
case "$(basename "$path")" in "2 presets "*.prfpset) ;; *) exit 1 ;; esac
grep -q '<Name>Scale_V1</Name>' "$path"
for bad in not-xml doctype; do
    printf '%s\0%s\0' "$tmp/shake.prfpset" "$tmp/$bad.prfpset" > "$job/request"
    rm -f "$job/result"
    PRNUX_JOIN_OUTPUT="$tmp/out" python3 -I scripts/join_presets.py --import "$job" 2> /dev/null
    IFS=$'\t' read -r kind message < "$job/result"
    [ "$kind" = error ] && [[ $message == "$bad.prfpset: "* ]]
done
echo "join_presets: ok"
