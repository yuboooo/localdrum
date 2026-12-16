# Third-party notices

localdrum is licensed under the GNU General Public License v3.0 only (see LICENSE). It includes or is built with:

## SwiftMIDI I/O (swift-midi-io, swift-midi-core) — MIT License
https://github.com/orchetect/swift-midi-io · https://github.com/orchetect/swift-midi-core
Copyright (c) 2026 Steffan Andrews - https://github.com/orchetect

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## SwiftTerm — MIT License (the terminal in the agent panel, compiled into localdrum.app)
<https://github.com/migueldeicaza/SwiftTerm>

```
Copyright (c) 2019-2026 Miguel de Icaza (https://github.com/migueldeicaza)
Copyright (c) 2017-2019, The xterm.js authors (https://github.com/xtermjs/xterm.js)
Copyright (c) 2014-2016, SourceLair Private Company (https://www.sourcelair.com)
Copyright (c) 2012-2013, Christopher Jeffrey (https://github.com/chjj/)

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to
permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of
the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO
THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## VexFlow — MIT License (bundled: Resources/notation/vexflow.js, licence in Resources/notation/VEXFLOW-LICENSE.txt)
https://github.com/vexflow/vexflow — Copyright (c) 2023-present VexFlow contributors; Copyright (c) 2010 Mohit
Muthanna Cheppudira. Music font: Bravura (SIL Open Font License 1.1), bundled inside vexflow.js.
Drum notation follows N. Weinberg, "Guide to Standardized Drumset Notation" (Percussive Arts Society).

## Chart maker (installed separately, not bundled)
`scripts/install-transcriber.sh` installs these into their own Python environment; localdrum runs them as a
separate process: Demucs (MIT, https://github.com/facebookresearch/demucs, htdemucs model), PyTorch (BSD-3),
librosa (ISC), NumPy / SciPy (BSD-3), soundfile (BSD-3), pretty_midi (MIT), and
ADTOF — M. Zehren, M. Alunno, P. Bientinesi, "High-Quality and Reproducible Automatic Drum Transcription From
Crowdsourced Data", Signals 4(4), 2023 (https://github.com/MZehren/ADTOF), PyTorch port by X. Riley
(https://github.com/xavriley/ADTOF-pytorch). **ADTOF's model is licensed CC BY-NC-SA 4.0: non-commercial use
only.** localdrum calls it if installed; it is not part of localdrum and not covered by localdrum's licence.
- Hi-hat open/closed and crash/ride by sustain on the drum stem — after X. Riley et al., arXiv 2509.24853
  (re-implemented).

## Methods (re-implemented, no code copied)
- Semi-adaptive NMF drum transcription — C. Dittmar and D. Gärtner, "Real-time transcription and separation of
  drum recordings based on NMF decomposition", DAFx 2014; C.-W. Wu and A. Lerch, "Drum transcription using
  partially fixed non-negative matrix factorization", EUSIPCO 2015.
- Beat tracking by dynamic programming — D. P. W. Ellis, "Beat Tracking by Dynamic Programming", Journal of New
  Music Research 36(1), 2007; as popularised by librosa's `beat_track` (ISC).
- Sample-counting metronome — Apple's "HelloMetronome" sample code pattern.
- Standard MIDI File format — MIDI Manufacturers Association, Standard MIDI Files 1.0.

## Sounds
- The Mac's built-in General MIDI sound bank (`gs_instruments.dls`), loaded from the system at run time, when the
  kit above isn't installed.
