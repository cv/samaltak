Object subclass: #SystemMonitorData
	instanceVariableNames: 'samples serial count lastCounters prevProcs prevTimes prevCount currProcs currTimes currCount pairsBuffer lastTime edenFill span totals totalsFrom named namedOld candProcs candTimes'
	classVariableNames: ''
	package: 'Tools'!

SystemMonitorData comment: 'I am what the System Monitor samples: a ring of the last few minutes of SystemMonitorSamples, taken by sample from Smalltalk vm statistics (VMStatistics) and the Processes'' cpuMicroseconds (as the Process Browser computes CPU shares). Samples are numbered (serial); sampleAt: answers one by number while it is in the ring.

For the CPU chart I keep each Process''s CPU over the shown span (span:), updated as samples come and leave, and the few busiest of them that the chart names (named, by slot; a Process keeps its slot while it stays among the busiest).

The VM does not report eden''s fill, only its size and the bytes allocated (counting eden''s content as allocated): I estimate it from the bytes allocated since a scavenge I make when I start, taking eden as full at each GC.

Samples are timed by the wall clock, which goes on across a restart of the image (a resumed snapshot, a rebuilt VM); the VM''s counters start again then, and so does my baseline (a gap in the charts).

	SystemMonitorData new start; sample; yourself'!

!SystemMonitorData methodsFor: 'initialization'!
initialize
	super initialize.
	samples := Array new: self class capacity.
	serial := 0.
	count := 0.
	span := 60000000.
	totals := IdentityDictionary new.
	totalsFrom := 1.
	named := Array new: self class namedCount.
	namedOld := Array new: self class namedCount.
	prevProcs := Array new: 32.
	prevTimes := Array new: 32.
	prevCount := 0.
	currProcs := Array new: 32.
	currTimes := Array new: 32.
	currCount := 0.
	pairsBuffer := Array new: 32.
	candProcs := Array new: 32.
	candTimes := Array new: 32
!
start
	"Take the baseline, after a scavenge that empties eden (the start of the eden estimate)."
	| free |
	free := Smalltalk vm scavenge.
	lastCounters := Smalltalk vm primStatistics.
	edenFill := ((lastCounters at: 7) - free) max: 0.
	self captureCpu.
	self swapCpuBuffers.
	lastTime := Time utcMicroseconds
! !

!SystemMonitorData methodsFor: 'sampling'!
captureCpu
	| n |
	currProcs isNil ifTrue: [
		currProcs := Array new: 32.
		currTimes := Array new: 32.
		currCount := 0].
	n := Processor liveProcessesInto: currProcs.
	[n > currProcs size] whileTrue: [
		currProcs := Array new: (n * 2 max: 32).
		currTimes := Array new: currProcs size.
		n := Processor liveProcessesInto: currProcs].
	1 to: n do: [:i | currTimes at: i put: (currProcs at: i) cpuMicroseconds].
	n + 1 to: currCount do: [:i | currProcs at: i put: nil].
	currCount := n
!
swapCpuBuffers
	| tmpP tmpT tmpC |
	tmpP := prevProcs. prevProcs := currProcs. currProcs := tmpP.
	tmpT := prevTimes. prevTimes := currTimes. currTimes := tmpT.
	tmpC := prevCount. prevCount := currCount. currCount := tmpC
!
sample
	"Take a sample of what happened since the previous one; answer it (nil after a restart: a new baseline). Processes are charged CPU time: idle is the rest of the interval (the VM waiting, or the OS running other threads)."
	| now counters idleProcess pairCount ended sum s slotIndex |
	lastCounters isNil ifTrue: [self start].
	self captureCpu.
	counters := Smalltalk vm primStatistics.
	(counters at: 8) < (lastCounters at: 8) ifTrue: [
		"The VM restarted: its counters start again."
		self start.
		^nil].
	now := Time utcMicroseconds.
	idleProcess := Processor idleProcess.
	pairCount := 0.
	sum := 0.
	1 to: currCount do: [:i | | p us oldUs dt |
		p := currProcs at: i.
		us := currTimes at: i.
		oldUs := 0.
		1 to: prevCount do: [:j |
			(prevProcs at: j) == p ifTrue: [oldUs := prevTimes at: j]].
		dt := us - oldUs.
		(dt > 0 and: [p ~~ idleProcess]) ifTrue: [
			pairCount + 2 > pairsBuffer size ifTrue: [
				| grown |
				grown := Array new: pairsBuffer size * 2.
				grown replaceFrom: 1 to: pairCount with: pairsBuffer startingAt: 1.
				pairsBuffer := grown].
			pairsBuffer at: pairCount + 1 put: p.
			pairsBuffer at: pairCount + 2 put: dt.
			pairCount := pairCount + 2.
			sum := sum + dt]].
	ended := 0.
	1 to: prevCount do: [:i | | p found |
		p := prevProcs at: i.
		found := false.
		1 to: currCount do: [:j | (currProcs at: j) == p ifTrue: [found := true]].
		found ifFalse: [ended := ended + (p cpuTime - (prevTimes at: i) max: 0)]].
	count = samples size ifTrue: [self forget: self firstSerial].
	slotIndex := serial \\ samples size + 1.
	s := samples at: slotIndex.
	s isNil ifTrue: [
		s := SystemMonitorSample new.
		samples at: slotIndex put: s].
	s setTime: now interval: now - lastTime.
	s setAllocated: (counters at: 8) - (lastCounters at: 8)
		scavenges: (counters at: 1) - (lastCounters at: 1)
		micros: (counters at: 3) - (lastCounters at: 3)
		fullGCs: (counters at: 2) - (lastCounters at: 2)
		micros: (counters at: 4) - (lastCounters at: 4).
	edenFill := self edenFillAfter: s size: (counters at: 7).
	s setOld: (counters at: 5) budget: (counters at: 6) edenSize: (counters at: 7) fill: edenFill.
	"the JIT's compiling is charged to no Process"
	ended := ended + ((counters at: 17) - (lastCounters at: 17)).
	s setCpuFrom: pairsBuffer count: pairCount idle: (now - lastTime - sum - ended max: 0) unaccounted: ended.
	1 to: pairCount do: [:i | pairsBuffer at: i put: nil].
	lastCounters := counters.
	self swapCpuBuffers.
	lastTime := now.
	serial := serial + 1.
	count := count + 1 min: samples size.
	self addSampleTotals: s.
	^s
!
cpuNow
	"Process -> cpuMicroseconds of every live Process."
	| d |
	d := IdentityDictionary new.
	Processor allProcesses do: [:p | d at: p put: p cpuMicroseconds].
	^d
!
edenFillAfter: aSample size: edenSize
	"The previous fill plus what was allocated, less a full eden for each GC (one empties it)."
	^((edenFill + aSample allocated - (aSample gcCount * edenSize)) max: 0) min: edenSize
! !

!SystemMonitorData methodsFor: 'ring'!
add: aSample
	count = samples size ifTrue: [self forget: self firstSerial].
	serial := serial + 1.
	count := count + 1 min: samples size.
	samples at: serial - 1 \\ samples size + 1 put: aSample.
	self addSampleTotals: aSample
!
addSampleTotals: aSample
	| buf n |
	buf := aSample cpuBuffer.
	n := aSample cpuCount.
	1 to: n by: 2 do: [:i | | p us old |
		p := buf at: i.
		us := buf at: i + 1.
		old := totals atOrNil: p.
		totals at: p put: (old isNil ifTrue: [us] ifFalse: [old + us])].
	[totalsFrom <= serial and: [(self sampleAt: totalsFrom) time <= (aSample time - span)]]
		whileTrue: [self forget: totalsFrom]
!
forget: aSerial
	"The sample aSerial leaves the span (or the ring)."
	| s buf n |
	aSerial < totalsFrom ifTrue: [^self].
	s := self sampleAt: aSerial.
	buf := s cpuBuffer.
	n := s cpuCount.
	1 to: n by: 2 do: [:i | | p old t |
		p := buf at: i.
		old := totals atOrNil: p.
		old isNil ifFalse: [
			t := old - (buf at: i + 1).
			t > 0 ifTrue: [totals at: p put: t] ifFalse: [totals removeKey: p ifAbsent: [nil]]]].
	totalsFrom := aSerial + 1
!
size
	^count
!
isEmpty
	^count = 0
!
serial
	"The number of the newest sample."
	^serial
!
firstSerial
	^serial - count + 1
!
sampleAt: aSerial
	^samples at: aSerial - 1 \\ samples size + 1
!
last
	^count = 0 ifTrue: [nil] ifFalse: [self sampleAt: serial]
!
serialAtOrAfter: aTime
	"The first sample at or after aTime µs (serial + 1 if none): the one whose interval holds aTime, if any."
	| lo hi mid |
	lo := self firstSerial.
	hi := serial + 1.
	[lo < hi] whileTrue: [
		mid := lo + hi // 2.
		(self sampleAt: mid) time < aTime ifTrue: [lo := mid + 1] ifFalse: [hi := mid]].
	^lo
!
sampleCovering: aTime
	"The sample whose interval holds aTime µs, or nil."
	| i s |
	i := self serialAtOrAfter: aTime.
	i > serial ifTrue: [^nil].
	s := self sampleAt: i.
	^s start <= aTime ifTrue: [s] ifFalse: [nil]
!
from: t0 to: t1 do: aBlock
	"aBlock value: aSample value: µs of its interval within t0 .. t1, for the samples overlapping it, oldest first."
	| i s |
	i := self serialAtOrAfter: t0.
	[i <= serial and: [(s := self sampleAt: i) start < t1]] whileTrue: [ | o |
		o := (s time min: t1) - (s start max: t0).
		o > 0 ifTrue: [aBlock value: s value: o].
		i := i + 1]
! !

!SystemMonitorData methodsFor: 'processes'!
span
	^span
!
span: microseconds
	"Rank the Processes by their CPU over the last microseconds."
	span = microseconds ifTrue: [^self].
	span := microseconds.
	totals := IdentityDictionary new.
	totalsFrom := count = 0 ifTrue: [serial + 1] ifFalse: [self serialAtOrAfter: self last time - span + 1].
	totalsFrom to: serial do: [:i | | s buf n |
		s := self sampleAt: i.
		buf := s cpuBuffer.
		n := s cpuCount.
		1 to: n by: 2 do: [:k | | p us old |
			p := buf at: k.
			us := buf at: k + 1.
			old := totals atOrNil: p.
			totals at: p put: (old isNil ifTrue: [us] ifFalse: [old + us])]]
!
totals
	"Process -> CPU µs over the span."
	^totals
!
named
	"The named Processes by slot (nil: a free slot)."
	^named
!
updateNamed
	"Fill free slots with the busiest Processes over the span; one that is not named takes the slot of the least busy named one when it is busier by 10% and 2% of the busiest, so slots neither flicker nor swap. Answer whether they changed."
	| n maxUs margin candCount changed |
	n := named size.
	namedOld isNil ifTrue: [namedOld := Array new: n].
	1 to: n do: [:i | namedOld at: i put: (named at: i)].
	1 to: n do: [:i | | p val |
		p := named at: i.
		p isNil ifFalse: [
			val := totals atOrNil: p.
			(val isNil or: [val <= 0]) ifTrue: [named at: i put: nil]]].
	maxUs := 0.
	candCount := 0.
	totals associationsDo: [:assoc | | p us inNamed |
		p := assoc key.
		us := assoc value.
		us > maxUs ifTrue: [maxUs := us].
		inNamed := false.
		1 to: n do: [:i | (named at: i) == p ifTrue: [inNamed := true]].
		inNamed ifFalse: [
			candCount = candProcs size ifTrue: [
				| gp gt |
				gp := Array new: candProcs size * 2.
				gt := Array new: candTimes size * 2.
				gp replaceFrom: 1 to: candCount with: candProcs startingAt: 1.
				gt replaceFrom: 1 to: candCount with: candTimes startingAt: 1.
				candProcs := gp.
				candTimes := gt].
			candCount := candCount + 1.
			candProcs at: candCount put: p.
			candTimes at: candCount put: us]].
	2 to: candCount do: [:i | | kp kt j |
		kp := candProcs at: i.
		kt := candTimes at: i.
		j := i - 1.
		[j >= 1 and: [(candTimes at: j) < kt]] whileTrue: [
			candProcs at: j + 1 put: (candProcs at: j).
			candTimes at: j + 1 put: (candTimes at: j).
			j := j - 1].
		candProcs at: j + 1 put: kp.
		candTimes at: j + 1 put: kt].
	margin := maxUs * 0.02.
	1 to: candCount do: [:ci | | p pt free weakest weakRank |
		p := candProcs at: ci.
		pt := candTimes at: ci.
		free := 0.
		1 to: n do: [:i | (free = 0 and: [(named at: i) isNil]) ifTrue: [free := i]].
		free > 0
			ifTrue: [named at: free put: p]
			ifFalse: [
				weakest := 1.
				weakRank := (totals atOrNil: (named at: 1)) ifNil: [0].
				2 to: n do: [:i | | r |
					r := (totals atOrNil: (named at: i)) ifNil: [0].
					r < weakRank ifTrue: [weakest := i. weakRank := r]].
				pt > (weakRank * 1.1 + margin) ifTrue: [named at: weakest put: p]]].
	1 to: candCount do: [:i | candProcs at: i put: nil].
	changed := false.
	1 to: n do: [:i |
		(named at: i) == (namedOld at: i) ifFalse: [changed := true].
		namedOld at: i put: nil].
	^changed
!
slotOf: aProcess
	^named indexOf: aProcess
! !

!SystemMonitorData class methodsFor: 'constants'!
capacity
	"Five minutes at 10 Hz, and room for late samples."
	^3200
!
interval
	"Milliseconds between samples."
	^100
!
namedCount
	^4
! !
