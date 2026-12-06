ToolPane subclass: #SystemMonitor
	instanceVariableNames: 'data span spanToggle samplingLabel heapReadout heapChart allocChart cpuReadout cpuChart statusBar timer tickBlock nextTick ticks hoverX hoverY hoverChart tipLines tipPoint heapKey heapCells cpuKey cpuSharesBuf lastSampleCount lastOwnTenths'
	classVariableNames: ''
	package: 'Tools'!

SystemMonitor comment: 'I am the System Monitor: the heap and the CPU over the last minute (or five), sampled ten times a second in my window''s Process (SystemMonitorData). Heap: old space in use against its budget, eden''s fill, the bytes allocated per second and the GCs with their pauses. CPU: the share of the VM''s time each Process used (the busiest named, the rest grouped, idle), and the VM''s total. Current values above each chart; hover a chart for the values at a time.

The charts paint only the new columns of their bitmaps (SystemMonitorChart), so I use little CPU myself; my own Process is one of those shown.

	SystemMonitor open.
	Tools open: #monitor.'!

!SystemMonitor methodsFor: 'initialization'!
initialize
	super initialize.
	span := 60000000.
	ticks := 0.
	data := SystemMonitorData new.
	data span: span.
	heapKey := Array new: 11.
	heapCells := Array new: 6.
	cpuSharesBuf := Array new: SystemMonitorData namedCount withAll: 0.
	cpuKey := Array new: 3 + (SystemMonitorData namedCount * 2).
	self build
!
build
	| toolbar |
	spanToggle := ToggleGroup options: (Array with: 60000000 -> '1 min' with: 300000000 -> '5 min').
	spanToggle name: 'span'; selection: span; onChange: [:key | self setSpan: key].
	samplingLabel := Label new font: #smallItalic; color: #ink3; align: #right; name: 'sampling'; yourself.
	toolbar := Row with: {
		spanToggle sizeToContent.
		(Button label: 'GC' action: [Smalltalk vm garbageCollect]) name: 'gc'; sizeToContent.
		samplingLabel flex: 1; yourself.
		(Label text: '■ live' font: #uiBold) align: #right; fixed: 40; yourself}.
	toolbar spacing: 6; padding: (8 @ 5 corner: 8 @ 5); fixed: 30.
	heapReadout := SystemMonitorReadout new name: 'heap-values'; fixed: 46; yourself.
	heapChart := SystemMonitorHeapChart new monitor: self; name: 'heap-chart'; yourself.
	allocChart := SystemMonitorAllocChart new monitor: self; name: 'alloc-chart'; fixed: 64; yourself.
	cpuReadout := SystemMonitorReadout new name: 'cpu-values'; fixed: 46; yourself.
	cpuChart := SystemMonitorCPUChart new monitor: self; name: 'cpu-chart'; yourself.
	statusBar := StatusBar new name: 'status'; yourself.
	self addAll: {
		toolbar.
		ProfilerRule new.
		PaneHeader title: 'Heap' right: 'old space · eden · budget · allocation · GC'.
		heapReadout.
		heapChart flex: 3; yourself.
		allocChart.
		SystemMonitorAxis new monitor: self; fixed: 16; yourself.
		ProfilerRule new.
		PaneHeader title: 'CPU' right: 'share of the VM''s time, by Process'.
		cpuReadout.
		cpuChart flex: 2; yourself.
		SystemMonitorAxis new monitor: self; fixed: 16; yourself.
		statusBar}
!
minimumWindowExtent
	^520 @ 480
! !

!SystemMonitor methodsFor: 'accessing'!
data
	^data
!
span
	"The µs the charts show."
	^span
!
heapChart
	^heapChart
!
allocChart
	^allocChart
!
cpuChart
	^cpuChart
!
heapReadout
	^heapReadout
!
cpuReadout
	^cpuReadout
!
statusBar
	^statusBar
!
ticks
	"Answer how many samples I took."
	^ticks
!
hoverX
	^hoverX
!
tipLines
	^tipLines
!
charts
	^Array with: heapChart with: allocChart with: cpuChart
! !

!SystemMonitor methodsFor: 'sampling'!
start
	"Take the baseline and sample ten times a second (in my window's Process)."
	data start.
	self scheduleTick
!
scheduleTick
	"Keep the phase: a sample that came late delays the next one less. The millisecond clock starts again with the image (a restart): then the phase does too."
	| w now interval delayMs |
	w := self window.
	w isNil ifTrue: [^self].
	interval := SystemMonitorData interval.
	now := Time millisecondClockValue.
	nextTick := (nextTick isNil or: [(now - nextTick) abs > interval])
		ifTrue: [now + interval]
		ifFalse: [nextTick + interval].
	delayMs := nextTick - now max: 10.
	timer isNil
		ifTrue: [
			tickBlock isNil ifTrue: [tickBlock := [self tick]].
			timer := w after: delayMs do: tickBlock]
		ifFalse: [timer rescheduleAfter: delayMs]
!
tick
	| w |
	w := self window.
	(w isNil or: [w isOpen not]) ifTrue: [^self].
	self sample.
	self scheduleTick
!
stop
	timer isNil ifFalse: [timer cancel. timer := nil]
!
windowClosed
	self stop
!
sample
	"Take a sample; the charts paint it when they draw next. The values and the named Processes change less often, so they can be read."
	| w |
	data sample.
	ticks := ticks + 1.
	ticks \\ 10 = 1 ifTrue: [data updateNamed].
	w := self window.
	(w notNil and: [w isCollapsed]) ifTrue: [^self].
	ticks \\ 5 = 1 ifTrue: [self updateValues].
	hoverX isNil ifFalse: [self updateTip].
	(hoverX isNil and: [w notNil and: [w canFastPatch and: [self tryFastPatchWindow: w]]]) ifTrue: [^self].
	heapChart ownDrawingChanged.
	allocChart ownDrawingChanged.
	cpuChart ownDrawingChanged.
	self requestRedraw
!
tryFastPatchWindow: aWindow
	| s slot list |
	s := aWindow world displayScale.
	(heapChart bringUpToDateFast: s) ifFalse: [^false].
	(allocChart bringUpToDateFast: s) ifFalse: [^false].
	(cpuChart bringUpToDateFast: s) ifFalse: [^false].
	slot := aWindow beginFastPatch.
	list := aWindow fastPatchListAt: slot.
	((heapChart patchInDisplayList: list)
		and: [(allocChart patchInDisplayList: list)
		and: [cpuChart patchInDisplayList: list]]) ifFalse: [^false].
	heapChart ownDrawingChanged.
	allocChart ownDrawingChanged.
	cpuChart ownDrawingChanged.
	aWindow commitFastPatch: slot.
	^true
!
setSpan: microseconds
	span = microseconds ifTrue: [^self].
	span := microseconds.
	data span: span.
	data updateNamed.
	spanToggle selection: span.
	self updateValues.
	self invalidate
! !

!SystemMonitor methodsFor: 'values'!
averageOver: microseconds do: aBlock
	"aBlock value: aSample value: weight, over the last microseconds; answer the µs covered."
	| t total |
	data isEmpty ifTrue: [^0].
	t := data last time.
	total := 0.
	data from: t - microseconds to: t do: [:s :o | total := total + o. aBlock value: s value: o].
	^total
!
cpuShares
	"Over the last second: {VM. named shares by slot. other. idle} (percent)."
	| named shares other idle total |
	named := data named.
	shares := Array new: named size withAll: 0.
	other := 0.
	idle := 0.
	total := self averageOver: 1000000 do: [:s :o | | f |
		f := o asFloat / (s interval max: 1).
		s processesDo: [:p :us | | slot |
			slot := named indexOf: p.
			slot > 0 ifTrue: [shares at: slot put: (shares at: slot) + (us * f)] ifFalse: [other := other + (us * f)]].
		other := other + (s unaccounted * f).
		idle := idle + (s idle * f)].
	total = 0 ifTrue: [total := 1].
	^Array with: (shares inject: other into: [:a :b | a + b]) * 100.0 / total with: (shares collect: [:x | x * 100.0 / total]) with: other * 100.0 / total with: idle * 100.0 / total
!
updateValues
	| s sz |
	data isEmpty ifTrue: [^self].
	s := data last.
	self updateHeapValuesFor: s.
	self updateCpuValues.
	sz := data size.
	sz = lastSampleCount ifFalse: [
		lastSampleCount := sz.
		samplingLabel text: 'every ', SystemMonitorData interval printString, ' ms', ProfilerFormat dot, (ProfilerFormat count: sz), ' samples'].
	self updateStatusBar
!
updateHeapValuesFor: s
	| t1 t0 serial idx alloc scavenges pause covered fulls lastFull k1 k2 k3 k4 k5 k6 k7 k8 k9 k10 k11 changed |
	t1 := s time.
	t0 := t1 - 5000000.
	serial := data serial.
	alloc := 0.
	scavenges := 0.
	pause := 0.
	covered := 0.
	idx := data serialAtOrAfter: t0.
	[idx <= serial] whileTrue: [ | x o |
		x := data sampleAt: idx.
		x start < t1 ifFalse: [idx := serial + 1] ifTrue: [
			o := (x time min: t1) - (x start max: t0).
			o > 0 ifTrue: [
				covered := covered + o.
				alloc := alloc + (x allocationRate * o).
				x time > t0 ifTrue: [scavenges := scavenges + x scavenges. pause := pause + x gcMicros]].
			idx := idx + 1]].
	covered = 0 ifTrue: [covered := 1].
	fulls := 0.
	lastFull := nil.
	idx := data serialAtOrAfter: t1 - span.
	idx to: serial do: [:i | | x |
		x := data sampleAt: i.
		x fullGCs > 0 ifTrue: [fulls := fulls + x fullGCs. lastFull := x]].
	k1 := self class bytesKey: s oldUsed.
	k2 := s oldUsed * 100 // (s oldBudget max: 1).
	k3 := self class bytesKey: s oldBudget.
	k4 := self class bytesKey: s edenFill.
	k5 := self class bytesKey: s edenSize.
	k6 := self class bytesKey: alloc / covered.
	k7 := (scavenges * 1000000.0 / covered * 10.0) rounded.
	k8 := (pause * 100.0 / covered * 10.0) rounded.
	k9 := fulls.
	k10 := lastFull isNil ifTrue: [-1] ifFalse: [lastFull fullGCMicros].
	k11 := lastFull isNil ifTrue: [self class ageKey: span] ifFalse: [self class ageKey: t1 - lastFull time].
	changed := false.
	((heapKey at: 1) = k1 and: [(heapKey at: 2) = k2]) ifFalse: [
		heapKey at: 1 put: k1; at: 2 put: k2.
		heapCells at: 1 put: (Array with: 'old' with: 'old space' with: (self class bytes: s oldUsed) with: k2 printString, '%' with: #l4).
		changed := true].
	(heapKey at: 3) = k3 ifFalse: [
		heapKey at: 3 put: k3.
		heapCells at: 2 put: (Array with: 'budget' with: 'budget' with: (self class bytes: s oldBudget) with: '' with: #dashed).
		changed := true].
	((heapKey at: 4) = k4 and: [(heapKey at: 5) = k5]) ifFalse: [
		heapKey at: 4 put: k4; at: 5 put: k5.
		heapCells at: 3 put: (Array with: 'eden' with: 'eden' with: '≈', (self class bytes: s edenFill) with: 'of ', (self class bytes: s edenSize) with: #l5).
		changed := true].
	(heapKey at: 6) = k6 ifFalse: [
		heapKey at: 6 put: k6.
		heapCells at: 4 put: (Array with: 'alloc' with: 'allocating' with: (self class rate: alloc / covered) with: '' with: #ink4).
		changed := true].
	((heapKey at: 7) = k7 and: [(heapKey at: 8) = k8]) ifFalse: [
		heapKey at: 7 put: k7; at: 8 put: k8.
		heapCells at: 5 put: (Array with: 'scavenges' with: 'scavenges' with: (ProfilerFormat oneDecimal: scavenges * 1000000.0 / covered), '/s' with: (self class percent: pause * 100.0 / covered), ' paused' with: #ink3).
		changed := true].
	((heapKey at: 9) = k9 and: [(heapKey at: 10) = k10 and: [(heapKey at: 11) = k11]]) ifFalse: [
		heapKey at: 9 put: k9; at: 10 put: k10; at: 11 put: k11.
		heapCells at: 6 put: (Array with: 'full-gcs' with: 'full GCs' with: fulls printString
			with: (lastFull isNil
				ifTrue: ['in ', (self class age: span)]
				ifFalse: [(ProfilerFormat ms: lastFull fullGCMicros), ', ', (self class age: t1 - lastFull time), ' ago'])
			with: #rule).
		changed := true].
	changed ifTrue: [heapReadout cells: heapCells copy]
!
updateCpuValues
	| named n t1 t0 serial idx other idle total vmSum vmPct idlePct otherPct vmT idleT otherT changed cells ci |
	named := data named.
	n := named size.
	1 to: n do: [:i | cpuSharesBuf at: i put: 0].
	other := 0.
	idle := 0.
	total := 0.
	t1 := data last time.
	t0 := t1 - 1000000.
	serial := data serial.
	idx := data serialAtOrAfter: t0.
	[idx <= serial] whileTrue: [ | s o |
		s := data sampleAt: idx.
		s start < t1 ifFalse: [idx := serial + 1] ifTrue: [
			o := (s time min: t1) - (s start max: t0).
			o > 0 ifTrue: [ | f buf cnt |
				total := total + o.
				f := o asFloat / (s interval max: 1).
				buf := s cpuBuffer.
				cnt := s cpuCount.
				ci := 1.
				[ci <= cnt] whileTrue: [ | p us slot |
					p := buf at: ci.
					us := buf at: ci + 1.
					slot := 0.
					1 to: n do: [:ni | (named at: ni) == p ifTrue: [slot := ni]].
					slot > 0
						ifTrue: [cpuSharesBuf at: slot put: (cpuSharesBuf at: slot) + (us * f)]
						ifFalse: [other := other + (us * f)].
					ci := ci + 2].
				other := other + (s unaccounted * f).
				idle := idle + (s idle * f)].
			idx := idx + 1]].
	total = 0 ifTrue: [total := 1].
	vmSum := other.
	1 to: n do: [:i | vmSum := vmSum + (cpuSharesBuf at: i)].
	vmPct := vmSum * 100.0 / total.
	idlePct := idle * 100.0 / total.
	otherPct := other * 100.0 / total.
	vmT := (vmPct * 10.0) rounded.
	idleT := (idlePct * 10.0) rounded.
	otherT := (otherPct * 10.0) rounded.
	changed := (cpuKey at: 1) ~= vmT or: [(cpuKey at: 2) ~= idleT or: [(cpuKey at: 3) ~= otherT]].
	1 to: n do: [:i | | p shT |
		p := named at: i.
		shT := p isNil ifTrue: [-1] ifFalse: [((cpuSharesBuf at: i) * 1000.0 / total) rounded].
		((cpuKey at: 3 + (i * 2 - 1)) == p and: [(cpuKey at: 3 + (i * 2)) = shT]) ifFalse: [changed := true]].
	changed ifFalse: [^self].
	cpuKey at: 1 put: vmT; at: 2 put: idleT; at: 3 put: otherT.
	ci := 2.
	1 to: n do: [:i | | p shT |
		p := named at: i.
		shT := p isNil ifTrue: [-1] ifFalse: [((cpuSharesBuf at: i) * 1000.0 / total) rounded].
		cpuKey at: 3 + (i * 2 - 1) put: p; at: 3 + (i * 2) put: shT.
		p isNil ifFalse: [ci := ci + 1]].
	cells := Array new: ci.
	cells at: 1 put: (Array with: 'vm' with: 'VM total' with: (self class percent: vmPct) with: (self class percent: idlePct), ' idle' with: #rule).
	ci := 1.
	1 to: n do: [:i | | p |
		p := named at: i.
		p isNil ifFalse: [
			ci := ci + 1.
			cells at: ci put: (Array with: 'process-', i printString with: (self class labelOf: p) with: (self class percent: (cpuSharesBuf at: i) * 100.0 / total) with: '' with: (#(#l1 #l2 #l3 #l4) at: i))]].
	cells at: ci + 1 put: (Array with: 'other' with: 'other' with: (self class percent: otherPct) with: '' with: #ink4).
	cpuReadout cells: cells
!
updateStatusBar
	| share tenths |
	share := self ownShare.
	tenths := (share * 10.0) rounded.
	tenths = lastOwnTenths ifTrue: [^self].
	lastOwnTenths := tenths.
	statusBar text: 'this window samples in its own Process: ', (self class percent: share), ' CPU over the last 5 s', ProfilerFormat dot, 'hover a chart for its values'
!
heapCellsFor: s
	| alloc scavenges pause fulls lastFull covered |
	alloc := 0.
	scavenges := 0.
	pause := 0.
	covered := self averageOver: 5000000 do: [:x :o |
		alloc := alloc + (x allocationRate * o).
		x time > (s time - 5000000) ifTrue: [scavenges := scavenges + x scavenges. pause := pause + x gcMicros]].
	covered = 0 ifTrue: [covered := 1].
	fulls := 0.
	lastFull := nil.
	(data serialAtOrAfter: s time - span) to: data serial do: [:i | | x |
		x := data sampleAt: i.
		x fullGCs > 0 ifTrue: [fulls := fulls + x fullGCs. lastFull := x]].
	^Array
		with: (Array with: 'old' with: 'old space' with: (self class bytes: s oldUsed) with: (s oldUsed * 100 // (s oldBudget max: 1)) printString, '%' with: #l4)
		with: (Array with: 'budget' with: 'budget' with: (self class bytes: s oldBudget) with: '' with: #dashed)
		with: (Array with: 'eden' with: 'eden' with: '≈', (self class bytes: s edenFill) with: 'of ', (self class bytes: s edenSize) with: #l5)
		with: (Array with: 'alloc' with: 'allocating' with: (self class rate: alloc / covered) with: '' with: #ink4)
		with: (Array with: 'scavenges' with: 'scavenges' with: (ProfilerFormat oneDecimal: scavenges * 1000000.0 / covered), '/s' with: (self class percent: pause * 100.0 / covered), ' paused' with: #ink3)
		with: (Array with: 'full-gcs' with: 'full GCs' with: fulls printString
			with: (lastFull isNil
				ifTrue: ['in ', (self class age: span)]
				ifFalse: [(ProfilerFormat ms: lastFull fullGCMicros), ', ', (self class age: s time - lastFull time), ' ago'])
			with: #rule)
!
cpuCells
	| shares cells named |
	shares := self cpuShares.
	named := data named.
	cells := OrderedCollection new.
	cells add: (Array with: 'vm' with: 'VM total' with: (self class percent: shares first) with: (self class percent: (shares at: 4)), ' idle' with: #rule).
	named doWithIndex: [:p :i |
		p isNil ifFalse: [
			cells add: (Array with: 'process-', i printString with: (self class labelOf: p) with: (self class percent: ((shares at: 2) at: i)) with: '' with: (#(#l1 #l2 #l3 #l4) at: i))]].
	cells add: (Array with: 'other' with: 'other' with: (self class percent: (shares at: 3)) with: '' with: #ink4).
	^cells asArray
!
ownShare
	"My window's Process's CPU over the last 5 s (percent)."
	| me used total t1 t0 serial idx |
	data isEmpty ifTrue: [^0].
	me := Processor activeProcess.
	used := 0.
	total := 0.
	t1 := data last time.
	t0 := t1 - 5000000.
	serial := data serial.
	idx := data serialAtOrAfter: t0.
	[idx <= serial] whileTrue: [ | s o |
		s := data sampleAt: idx.
		s start < t1 ifFalse: [idx := serial + 1] ifTrue: [
			o := (s time min: t1) - (s start max: t0).
			o > 0 ifTrue: [
				total := total + o.
				used := used + ((s timeFor: me) * o asFloat / (s interval max: 1))].
			idx := idx + 1]].
	^total = 0 ifTrue: [0] ifFalse: [used * 100.0 / total]
! !

!SystemMonitor methodsFor: 'hover'!
hover: aPointOrNil in: aChart
	aPointOrNil isNil
		ifTrue: [hoverX := nil. hoverChart := nil. tipLines := nil]
		ifFalse: [
			hoverX := aPointOrNil x.
			hoverY := aPointOrNil y.
			hoverChart := aChart].
	self updateTip
!
updateTip
	| t s |
	tipLines := nil.
	hoverChart isNil ifFalse: [
		t := hoverChart timeAtX: hoverX.
		s := t isNil ifTrue: [nil] ifFalse: [data sampleCovering: t].
		s isNil ifFalse: [
			tipLines := hoverChart tipLinesFor: s.
			tipPoint := hoverChart pointInWindow: hoverX @ hoverY]].
	self charts do: [:each | each invalidateOverlay].
	self invalidateOverlay
!
heapTipLinesFor: s
	| gc |
	gc := OrderedCollection new.
	s scavenges > 0 ifTrue: [gc add: (self class count: s scavenges of: 'scavenge'), ' ', (ProfilerFormat ms: s scavengeMicros)].
	s fullGCs > 0 ifTrue: [gc add: (self class count: s fullGCs of: 'full GC'), ' ', (ProfilerFormat ms: s fullGCMicros)].
	gc isEmpty ifTrue: [gc add: 'no GC'].
	^Array
		with: (self class age: data last time - s time), ' ago', ProfilerFormat dot, (self class bytes: s oldUsed + s edenFill), ' in use'
		with: 'old space ', (self class bytes: s oldUsed), ' of ', (self class bytes: s oldBudget), ' budget'
		with: 'eden ≈', (self class bytes: s edenFill), ' of ', (self class bytes: s edenSize)
		with: 'allocating ', (self class rate: s allocationRate)
		with: (gc inject: '' into: [:a :b | a isEmpty ifTrue: [b] ifFalse: [a, ProfilerFormat dot, b]])
!
cpuTipLinesFor: s
	| pairs lines |
	pairs := OrderedCollection new.
	s processesDo: [:p :us | pairs add: p -> us].
	pairs := pairs asArray sort: [:a :b | a value > b value].
	lines := OrderedCollection new.
	lines add: (self class age: data last time - s time), ' ago', ProfilerFormat dot, 'VM ', (self class percent: s vmShare * 100).
	(pairs first: (pairs size min: 5)) do: [:each |
		lines add: (self class labelOf: each key), ' ', (self class percent: each value * 100.0 / (s interval max: 1))].
	pairs size > 5 ifTrue: [lines add: (pairs size - 5) printString, ' more'].
	lines add: 'idle ', (self class percent: s idle * 100.0 / (s interval max: 1)).
	^lines asArray
!
drawOverlayOn: aCanvas
	"The hover tip (as the Profiler's)."
	| bold italic w h x y r |
	tipLines isNil ifTrue: [^self].
	bold := self theme font: #codeSmallBold.
	italic := self theme font: #smallItalic.
	w := bold widthOf: tipLines first.
	tipLines allButFirst do: [:l | w := w max: (italic widthOf: l)].
	w := (w + 16) min: 420.
	h := 10 + 17 + (tipLines size - 1 * 16).
	x := tipPoint x + 14.
	y := tipPoint y + 16.
	x + w > (self width - 6) ifTrue: [x := tipPoint x - w - 10].
	y + h > (self height - 6) ifTrue: [y := tipPoint y - h - 10].
	r := x @ y extent: w @ h.
	aCanvas fillRect: (r translateBy: 2 @ 2) color: self theme ink.
	aCanvas fillRect: r color: self theme paper.
	aCanvas strokeRect: r color: self theme ink width: 1.
	aCanvas clip: (r insetBy: 1) during: [
		aCanvas drawString: tipLines first at: (x + 8) @ (y + 5) font: bold color: self theme ink.
		tipLines allButFirst doWithIndex: [:l :i |
			aCanvas drawString: l at: (x + 8) @ (y + 6 + 17 + (i - 1 * 16)) font: italic color: self theme ink]]
! !

!SystemMonitor class methodsFor: 'formatting'!
bytes: anInteger
	^self megabytes: anInteger / 1048576.0
!
bytesKey: anInteger
	| mb |
	mb := anInteger / 1048576.0.
	mb >= 1000 ifTrue: [^3000000 + (mb / 1024.0 * 10.0) rounded].
	mb >= 100 ifTrue: [^2000000 + mb rounded].
	mb >= 1 ifTrue: [
		mb = mb rounded ifTrue: [^1500000 + mb rounded].
		^1000000 + (mb * 10.0) rounded].
	^(mb * 1024.0) rounded
!
megabytes: mb
	mb >= 1000 ifTrue: [^(ProfilerFormat oneDecimal: mb / 1024.0), ' GB'].
	mb >= 100 ifTrue: [^mb rounded printString, ' MB'].
	mb >= 1 ifTrue: [^(mb = mb rounded ifTrue: [mb rounded printString] ifFalse: [ProfilerFormat oneDecimal: mb]), ' MB'].
	^(mb * 1024) rounded printString, ' KB'
!
rate: bytesPerSecond
	^(self bytes: bytesPerSecond), '/s'
!
percent: aNumber
	^(ProfilerFormat oneDecimal: aNumber), '%'
!
age: microseconds
	"10.2 s, 2 min"
	microseconds >= 120000000 ifTrue: [^(microseconds / 60000000) rounded printString, ' min'].
	^ProfilerFormat seconds: microseconds
!
ageKey: microseconds
	microseconds >= 120000000 ifTrue: [^1000000 + (microseconds / 60000000) rounded].
	^(microseconds / 100000.0) rounded
!
count: n of: aString
	^n printString, ' ', aString, (n = 1 ifTrue: [''] ifFalse: ['s'])
!
labelOf: aProcess
	^aProcess name ifNil: ['a Process']
! !

!SystemMonitor class methodsFor: 'opening'!
open
	"Open the System Monitor (or bring the open one to the front)."
	^self openAt: nil
!
openAt: aPointOrNil
	| existing |
	existing := Tools windowOf: self.
	existing isNil ifFalse: [existing focus. ^existing].
	^self openIn: (Tools placeAt: aPointOrNil extent: 800 @ 660)
!
openIn: aRectangle
	| monitor window |
	monitor := self new.
	window := monitor openIn: aRectangle title: 'System Monitor'.
	window do: [monitor start].
	^window
!
initialize
	ToolsMenu register: 'System Monitor' description: 'heap', ProfilerFormat dot, 'CPU' group: #tools order: 45 action: [:point | self openAt: point].
	Tools registerOpener: #monitor with: [:arg | self open]
! !
