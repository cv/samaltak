Object subclass: #BenchSlides
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'BenchSlides'!

BenchSlides comment: 'I am the deck of the ARM64 benchmark results (BenchData): one method per slide, each drawing with a SlidePainter in 1280 × 720. Every system keeps its color (SlidePainter>>colorOf:); ratios are shown as speedups, Pharo''s time over Samaltak''s, on a log scale around 1×.'!

!BenchSlides methodsFor: 'deck'!
slideSelectors
	^#(#title: #method: #overview: #awfy: #micro: #realWorld: #adverse: #extremem: #benchmarksGame: #compile: #legacy: #platforms: #takeaways:)
! !

!BenchSlides methodsFor: 'slides'!
title: p
	| tiles |
	p text: 'SAMALTAK · BENCHMARKS · ARM64' at: 64 @ 96 font: (p font: 16 bold: true) color: p accent.
	p text: 'Samaltak vs Pharo 12 and 14' at: 64 @ 124 font: (p font: 60 bold: true) color: p ink.
	p text: 'Apple M2 Max · the same 280 MiB object heap for every VM · whole-process wall time' at: 64 @ 206 font: (p font: 22 bold: false) color: p dim.
	tiles := Array
		with: (Array with: #opt with: (self speedup: BenchData allShared first) with: 'optimizing JIT vs Pharo 14' with: 'geomean of 56 workloads')
		with: (Array with: #baseline with: (self speedup: (BenchData allShared at: 2)) with: 'baseline JIT vs Pharo 14' with: 'cold runs favor the fast compiler')
		with: (Array with: #pharo14 with: (BenchData allShared at: 5) printString, ' / 56' with: 'workloads where opt beats Pharo 14' with: 'the one loss: AdvBecome').
	tiles doWithIndex: [:t :i |
		| x |
		x := 64 + ((i - 1) * 392).
		p fill: (x @ 320 extent: 360 @ 4) color: (p colorOf: t first).
		p text: (t at: 2) at: x @ 340 font: (p font: 88 bold: true) color: p ink.
		p text: (t at: 3) at: x @ 452 font: (p font: 20 bold: true) color: p ink.
		p text: (t at: 4) at: x @ 482 font: (p font: 18 bold: false) color: p dim].
	p text: '28 November 2026 · main 11db0f9' at: 64 @ 580 font: (p font: 18 bold: false) color: p dim
!
method: p
	| y |
	self heading: 'How it was measured' sub: 'The AMD64 run of the same day, repeated on Apple silicon' on: p.
	y := self bullets: #(
		'Every VM gets the same object space: 256 MiB old + 24 MiB young space.'
		'Samaltak: --max-heap 256 --eden 16. Pharo: --maxOldSpaceSize=268435456 --edenSize=24133632.'
		'Wall time of the whole process: start, image load, file-in, compiling, JIT, one lap, exit.'
		'Median of 3 fresh processes per workload; a suite''s number is the geomean of its ratios.'
		'Every step started on a quiet machine (1-minute load ≤ 3), one VM at a time.'
		'Samaltak 11db0f9 (clang 21, no PGO) · Pharo 12 on VM 10.3.12 · Pharo 14 on VM 12.0.6.')
		top: 160 on: p.
	self legend: #(#(#opt 'Samaltak opt (optimizing JIT)') #(#baseline 'Samaltak baseline JIT') #(#none 'Samaltak interpreter') #(#pharo12 'Pharo 12') #(#pharo14 'Pharo 14'))
		at: 64 @ (y + 36) on: p
!
overview: p
	| rows |
	rows := BenchData suites collect: [:r | Array with: (r at: 1) with: (r at: 2) with: (r at: 3)].
	self heading: 'Faster than Pharo 14 in every suite' sub: 'Speedup over Pharo 14, geomean per suite; baseline wins short runs, opt longer ones' on: p.
	self speedChart: rows series: #(#(2 #opt 'opt') #(3 #baseline 'baseline')) against: 'Pharo 14' top: 180 bottom: 600 on: p
!
awfy: p
	self suite: BenchData awfy title: 'Are We Fast Yet' sub: '14 classic benchmarks, one lap each in a fresh process' on: p
!
micro: p
	self suite: BenchData micro title: 'Micro' sub: 'Sends, blocks, loops, floats, dictionaries, strings, allocation' on: p
!
realWorld: p
	self suite: BenchData realworld title: 'Real-world' sub: '16 programs against each system''s own class library; opt wins where code runs long' on: p
!
adverse: p
	self suite: BenchData adverse title: 'Adverse' sub: 'Picked where Pharo 12 used to win; only become: still loses' on: p
!
extremem: p
	| rows |
	self heading: 'Extremem: 4.7× faster, at 1.9× the memory' sub: 'A simulated web shop under GC pressure: 35 simulated minutes, all 12 runs agree' on: p.
	rows := BenchData extremem.
	self bars: (rows collect: [:r | Array with: r first with: (r at: 2) with: ((r at: 2) printShowingDecimalPlaces: 1), ' s'])
		title: 'Process wall time' max: 100 left: 64 right: 600 top: 190 bottom: 560 on: p.
	self bars: (rows collect: [:r | Array with: r first with: (r at: 4) with: ((r at: 4) printShowingDecimalPlaces: 0), ' MiB'])
		title: 'Peak RSS' max: 450 left: 680 right: 1216 top: 190 bottom: 560 on: p
!
benchmarksGame: p
	| rows |
	rows := BenchData benchmarksGame collect: [:r | Array with: (r at: 1) with: (r at: 2)].
	self heading: 'The Benchmarks Game: 13 of 13' sub: 'opt vs Pharo 14, every output identical (MD5); 5.6× geomean (5.1× vs Pharo 12)' on: p.
	self speedChart: rows series: #(#(2 #opt 'opt')) against: 'Pharo 14' top: 160 bottom: 610 on: p
!
compile: p
	| rows f |
	self heading: 'Compiling: opt pays, and still wins' sub: 'AWFY''s first laps, summed: opt compiles 9× slower per unit than Cog, yet finishes 4.2× sooner' on: p.
	rows := BenchData compile.
	self bars: (rows collect: [:r | Array with: r first with: (r at: 2) with: ((r at: 2) printShowingDecimalPlaces: 0), ' ms', ' (compiling ', ((r at: 3) printShowingDecimalPlaces: 0), ')'])
		title: 'First laps, ms (lighter: compiling)' max: 1800 left: 64 right: 760 top: 190 bottom: 470 on: p.
	"The compile time of each bar, drawn lighter over its start."
	rows doWithIndex: [:r :i |
		| geo |
		geo := self barGeometry: i of: rows size top: 190 bottom: 470.
		p fill: ((self labelWidth + 64 + 16) @ geo first extent: ((r at: 3) / 1800 * (760 - 64 - self labelWidth - 16 - 150)) @ geo last)
			color: (Color white alpha: 0.45)].
	f := p font: 18 bold: false.
	p text: 'Compile µs per unit' at: 840 @ 156 font: (p font: 18 bold: true) color: p ink.
	rows doWithIndex: [:r :i |
		| y |
		y := 200 + ((i - 1) * 90).
		p fill: (840 @ y extent: 4 @ 64) color: (p colorOf: r first).
		p text: ((r at: 4) printShowingDecimalPlaces: 1) at: 860 @ (y - 4) font: (p font: 44 bold: true) color: p ink.
		p text: (self nameOf: r first) at: 860 @ (y + 44) font: f color: p dim].
	p text: 'opt: 27% of its first laps go to compiling; baseline and Cog: 0.2–0.3%.' at: 64 @ 520 font: (p font: 20 bold: false) color: p dim
!
legacy: p
	| rows |
	self heading: 'The legacy microbenchmarks' sub: 'Nine classic loops, compiled from source in each fresh process; median of 7' on: p.
	rows := BenchData legacy.
	self bars: (rows collect: [:r | Array with: r first with: (r at: 2) with: ((r at: 2) printShowingDecimalPlaces: 0), ' ms'])
		title: 'Process wall time' max: 800 left: 64 right: 1216 top: 190 bottom: 560 on: p
!
platforms: p
	| rows |
	rows := BenchData suites collect: [:r | Array with: (r at: 1) with: (r at: 2) with: (r at: 4)].
	self heading: 'ARM64 widens the lead' sub: 'opt vs Pharo 14, same flags and workloads; only Extremem gains more on AMD64' on: p.
	self speedChart: rows series: #(#(2 #opt 'ARM64 (M2 Max)') #(3 #amd64 'AMD64 (EPYC 7B13)')) against: 'Pharo 14' top: 180 bottom: 600 on: p
!
takeaways: p
	self heading: 'Takeaways' sub: '' on: p.
	self bullets: #(
		'Cold, whole process: the baseline JIT is 5.6× and opt 3.9× faster than Pharo 14.'
		'opt spends 27% of AWFY''s first laps compiling; it pays off where code runs longer: Extremem 4.7×, the Benchmarks Game 5.6×.'
		'One loss in 56 workloads: AdvBecome, where become: takes about 2× Pharo''s time.'
		'Memory: Samaltak peaks near 430 MiB on Extremem, Pharo near 230 MiB, with the same heap budget.'
		'Pharo 14 is slower than Pharo 12 here: Extremem 93 s against 71 s.'
		'The lead is wider on ARM64 than on AMD64: opt 3.9× against 2.6× over Pharo 14.')
		top: 130 on: p
! !

!BenchSlides methodsFor: 'parts'!
heading: aString sub: subString on: p
	p text: aString at: 64 @ 40 font: (p font: 40 bold: true) color: p ink.
	subString isEmpty ifFalse: [p text: subString at: 64 @ 98 font: (p font: 20 bold: false) color: p dim]
!
bullets: anArray top: y on: p
	"Answer the y below the last bullet."
	| f top |
	f := p font: 24 bold: false.
	top := y.
	anArray do: [:each |
		p fill: (64 @ (top + ((p lineHeightOf: f) / 2) - 3) extent: 6 @ 6) color: p accent.
		top := (self wrap: each at: 88 @ top width: 1128 font: f on: p) + 18].
	^top
!
wrap: aString at: aPoint width: w font: f on: p
	"Draw aString wrapped at spaces to w; answer the y below it."
	| words line y |
	words := aString substrings: ' '.
	line := ''.
	y := aPoint y.
	words do: [:word |
		| next |
		next := line isEmpty ifTrue: [word] ifFalse: [line, ' ', word].
		((p widthOf: next font: f) > w and: [line notEmpty])
			ifTrue: [
				p text: line at: aPoint x @ y font: f color: p ink.
				y := y + (p lineHeightOf: f) + 4.
				line := word]
			ifFalse: [line := next]].
	line isEmpty ifFalse: [p text: line at: aPoint x @ y font: f color: p ink. y := y + (p lineHeightOf: f)].
	^y
!
legend: pairs at: aPoint on: p
	| x f |
	x := aPoint x.
	f := p font: 18 bold: false.
	pairs do: [:pair |
		p fill: (x @ (aPoint y + 4) extent: 14 @ 14) color: (p colorOf: pair first).
		p text: (pair at: 2) left: x + 22 middle: aPoint y + 11 font: f color: p ink.
		x := x + 22 + (p widthOf: (pair at: 2) font: f) + 32]
!
suite: rows title: aString sub: subString on: p
	self heading: aString sub: subString on: p.
	self speedChart: rows series: #(#(2 #opt 'opt') #(3 #baseline 'baseline')) against: 'Pharo 14' top: 175 bottom: 610 on: p
! !

!BenchSlides methodsFor: 'charts'!
speedup: aRatio
	^(1 / aRatio printShowingDecimalPlaces: 1), '×'
!
labelWidth
	^220
!
speedChart: rows series: series against: aString top: top bottom: bottom on: p
	"Rows: label, then ratios (Samaltak / Pharo; 0: none). Series: the column of a ratio, its color's system and name. A bar per ratio from 1× to the speedup, log scale from 0.5× to 16×."
	| x0 x1 lo hi xOf rowH barH f small axisY |
	x0 := 64 + self labelWidth + 24.
	x1 := 1150.
	lo := -1. hi := 4.
	xOf := [:v | x0 + ((((v max: 0.5) min: 16) ln / 2 ln) - lo / (hi - lo) * (x1 - x0))].
	rowH := bottom - top / rows size.
	barH := ((rowH - 8) / series size - 2 min: 16) max: 4.
	f := p font: (rowH > 40 ifTrue: [20] ifFalse: [16]) bold: false.
	small := p mono: (barH >= 12 ifTrue: [13] ifFalse: [11]).
	axisY := bottom + 6.
	#(0.5 1 2 4 8 16) do: [:t |
		| x |
		x := xOf value: t.
		p line: x @ top to: x @ bottom color: (t = 1 ifTrue: [p faint] ifFalse: [p grid]) width: (t = 1 ifTrue: [2] ifFalse: [1]).
		p text: (t = 0.5 ifTrue: ['0.5×'] ifFalse: [t printString, '×']) center: x top: axisY font: (p mono: 13) color: p dim].
	p text: '× faster than ', aString, ' (log scale)' center: (x0 + x1) / 2 top: axisY + 22 font: (p font: 15 bold: false) color: p dim.
	series size > 1 ifTrue: [
		self legend: (series collect: [:s | Array with: (s at: 2) with: (s at: 3)])
			at: x0 @ (top - 30) on: p].
	rows doWithIndex: [:row :i |
		| y0 |
		y0 := top + ((i - 1) * rowH).
		p text: row first right: 64 + self labelWidth middle: y0 + (rowH / 2) font: f color: p ink.
		series doWithIndex: [:s :j |
			| ratio v y xa xb label |
			ratio := row at: s first.
			ratio > 0 ifTrue: [
				v := 1 / ratio.
				y := y0 + (rowH - (series size * (barH + 2)) / 2) + ((j - 1) * (barH + 2)).
				xa := xOf value: 1.
				xb := xOf value: v.
				p fill: ((xa min: xb) @ y corner: (xa max: xb) @ (y + barH)) color: (p colorOf: (s at: 2)).
				label := self speedup: ratio.
				v >= 1
					ifTrue: [p text: label left: xb + 6 middle: y + (barH / 2) font: small color: p dim]
					ifFalse: [p text: label left: xa + 6 middle: y + (barH / 2) font: small color: p dim]]]]
!
barGeometry: i of: n top: top bottom: bottom
	"The y and the height of bar i of n."
	| rowH barH |
	rowH := bottom - top / n.
	barH := rowH - 14 min: 40.
	^Array with: top + ((i - 1) * rowH) + (rowH - barH / 2) with: barH
!
bars: rows title: aString max: max left: left right: right top: top bottom: bottom on: p
	"Rows: system, value, label. A bar per row, linear from 0 to max; the label after it."
	| x0 width f |
	x0 := left + self labelWidth + 16.
	width := right - x0 - 150.
	f := p font: 18 bold: false.
	p text: aString at: left @ (top - 34) font: (p font: 18 bold: true) color: p ink.
	p line: x0 @ top to: x0 @ bottom color: p faint width: 1.
	rows doWithIndex: [:r :i |
		| geo w |
		geo := self barGeometry: i of: rows size top: top bottom: bottom.
		w := (r at: 2) / max * width.
		p text: (self nameOf: r first) right: x0 - 12 middle: geo first + (geo last / 2) font: f color: p ink.
		p fill: (x0 @ geo first extent: w @ geo last) color: (p colorOf: r first).
		p text: (r at: 3) left: x0 + w + 8 middle: geo first + (geo last / 2) font: (p mono: 14) color: p dim]
!
nameOf: aSymbol
	aSymbol == #opt ifTrue: [^'Samaltak opt'].
	aSymbol == #baseline ifTrue: [^'Samaltak baseline'].
	aSymbol == #none ifTrue: [^'Samaltak interpreter'].
	aSymbol == #pharo12 ifTrue: [^'Pharo 12'].
	aSymbol == #pharo14 ifTrue: [^'Pharo 14 (Cog)'].
	^aSymbol asString
! !
