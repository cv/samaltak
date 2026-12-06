TestCase subclass: #ProfilerTest
	instanceVariableNames: 'workers'
	classVariableNames: ''
	package: 'Tests-Profiling'!

ProfilerTest comment: 'Integration tests of the sampling profiler against real samples: CPU-bound worker processes, an allocating process, wraparound of small rings, overhead, tree consistency, range and process filtering, frame records and marks.'!

!ProfilerTest methodsFor: 'running'!
setUp
	workers := OrderedCollection new
! !

!ProfilerTest methodsFor: 'workloads'!
factorialLoop
	[true] whileTrue: [(1 to: 1000) inject: 1 into: [:product :each | product * each]]
!
floatLoop
	| x |
	x := 0.0.
	[true] whileTrue: [1 to: 1000 do: [:i | x := x + (i asFloat sqrt * 1.5) sin]]
!
compileLoop
	[true] whileTrue: [Compiler evaluate: '(1 to: 10) inject: 0 into: [:a :b | a + (b printString: 16) size]']
!
allocateArrays
	| keep |
	[true] whileTrue: [keep := Array new: 1000]
!
allocateInLoop
	[true] whileTrue: [Array basicNew: 1000]
!
busyFor: milliseconds
	"Keep this process busy (deep enough stacks) for milliseconds."
	| t |
	t := Time millisecondClockValue.
	[Time millisecondClockValue - t < milliseconds] whileTrue: [300 factorial]
!
busyFor: milliseconds untilSamples: n
	"Keep this process busy for milliseconds, and on a loaded machine (fewer samples a millisecond) until the running profiler has recorded n CPU samples meanwhile, at most 10 s."
	| n0 t |
	n0 := self cpuSamplesSoFar.
	t := Time millisecondClockValue.
	self busyFor: milliseconds.
	[self cpuSamplesSoFar - n0 < n and: [Time millisecondClockValue - t < 10000]] whileTrue: [self busyFor: 1]
!
fork: aSelector named: aString
	^workers add: (self fork: [self perform: aSelector] named: aString at: Processor userBackgroundPriority)
!
sleep: milliseconds
	"Let the workers run for milliseconds (the profiled time window)."
	(Delay forMilliseconds: milliseconds) wait
!
cpuSamplesSoFar
	"The running profiler's CPU samples so far: it counts those the VM recorded in place only as it drains them (every 1024, or at a query), so it is flushed first; else a drain soon after the start would count those of before it."
	Profiler default flushSamples.
	^Profiler default cpuSampleCount
!
sleep: milliseconds untilSamples: n
	"Let the workers run for milliseconds, and on a loaded machine (fewer samples a millisecond) until the running profiler has recorded n CPU samples meanwhile, at most 10 s."
	| n0 t |
	n0 := self cpuSamplesSoFar.
	t := Time millisecondClockValue.
	self sleep: milliseconds.
	[self cpuSamplesSoFar - n0 < n and: [Time millisecondClockValue - t < 10000]] whileTrue: [self sleep: 10]
!
processNamesOf: samples
	"The names of the samples' Processes, each once with its count."
	| bag |
	bag := Bag new.
	samples do: [:s | bag add: (s process ifNil: ['nil'] ifNotNil: [:p | p name ifNil: ['?']])].
	^String streamContents: [:w | bag asSet do: [:n | w nextPutAll: n; nextPut: $×; print: (bag occurrencesOf: n); space]]
!
stopWorkers
	workers do: [:p | p terminate].
	workers := OrderedCollection new
! !

!ProfilerTest methodsFor: 'helpers'!
assertConsistent: aNode
	"Every node's children plus its self weight add up to its weight."
	aNode do: [:node | | sum |
		sum := node children inject: 0 into: [:a :each | a + each weight].
		self assert: sum + node selfWeight = node weight.
		self assert: sum <= node weight.
		node children do: [:each | self assert: each parent == node]]
!
withProfiler: aProfiler do: aBlock
	"Run aBlock with aProfiler as the running system profiler, then restore the default one."
	| old |
	old := Profiler default.
	old stop.
	Profiler default: aProfiler.
	aProfiler start.
	^[aBlock value] ensure: [
		aProfiler stop.
		Profiler default: old.
		old start]
!
smallRing
	"A ring of 1024 bytes of records (64 allocation samples without a stack)."
	^StackRing bytes: (StackRing bytes: 0 depth: 8) tableBytes + 16 + 1024 depth: 8
!
stackOf: aSample includes: aSelector
	^aSample stack anySatisfy: [:f | f method selector == aSelector and: [f methodClass == ProfilerTest]]
!
inQuery: aSample
	"Whether aSample is of an allocation the test's own query of the profile made."
	^aSample stack anySatisfy: [:f | f methodClass == Profiler or: [f methodClass == Profiler class or: [f methodClass == StackRing]]]
!
worker: aSample in: aSelector
	"Whether a sample of a worker (fork:named:) is in its loop aSelector, or in its block before it got there: a sample due as it starts is of the block's entry (flag 8), before perform: activates the loop."
	^(self stackOf: aSample includes: aSelector) or: [
		aSample stack notEmpty and: [aSample stack first method selector == #fork:named: and: [aSample stack first methodClass == ProfilerTest]]]
!
allocDown: d size: n
	"d activations of me, then an Array of n."
	^d <= 1 ifTrue: [Array new: n] ifFalse: [self allocDown: d - 1 size: n]
! !

!ProfilerTest methodsFor: 'tests'!
testHandOversArmNoTimerPerSwitch
	"With the profiler stopped (as applications run), the time slice's deadline is the Ticker's only timer: two Processes handing the CPU to each other 10,000 times (a signal and a wait each) must not set or clear it at every switch (vmStats 43; it was twice a switch), only about once a slice."
	| running a b done before arms |
	running := Profiler default isRunning.
	Profiler default stop.
	[a := Semaphore new.
	 b := Semaphore new.
	 done := Semaphore new.
	 [10000 timesRepeat: [a wait. b signal]. done signal] fork.
	 before := Smalltalk vm statistics timerArms.
	 10000 timesRepeat: [a signal. b wait].
	 arms := Smalltalk vm statistics timerArms - before.
	 done wait] ensure: [running ifTrue: [Profiler default start]].
	self assert: arms < 1000 description: [arms printString, ' timer arms in 20,000 switches']
!
testStackRingRecordDoesNotAllocate
	| running ring proc before allocated |
	running := Profiler default isRunning.
	Profiler default stop.
	proc := [Semaphore new wait] fork.
	Processor yield.
	[ring := self smallRing.
	 1 to: 500 do: [:i | ring record: proc flags: 0].
	 before := Smalltalk vm statistics bytesAllocated.
	 1 to: 200 do: [:i | ring record: proc flags: 0].
	 allocated := Smalltalk vm statistics bytesAllocated - before]
		ensure: [
			proc terminate.
			running ifTrue: [Profiler default start]].
	self assert: allocated < 2048 description: [allocated printString, ' bytes allocated for 200 StackRing records']
!
testAlwaysOn
	| profiler t0 profile |
	profiler := Profiler default.
	self assert: profiler isRunning.
	self assert: (Smalltalk startUpList includes: #Profiler).
	"Sampling is timer-interrupt-driven: the timer process records the samples."
	self assert: profiler samplerProcess == Delay timerProcess.
	self assert: profiler samplerProcess priority = 80.
	self assert: profiler interval = 1000.
	self assert: profiler byteSize = (1024 * 1024).
	t0 := Time microsecondClockValue.
	"Busy until 50 samples arrived (about 50 ms at 1000 samples/s), at most 5 s."
	[self busyFor: 10.
	profile := Profiler from: t0 to: Time microsecondClockValue.
	profile samples size < 50 and: [profile stop - t0 < 5000000]] whileTrue.
	self assert: profile samples size >= 50.
	"At most one sample per interval (1 ms), plus slack for the range boundaries."
	self assert: profile samples size <= ((profile stop - t0) // 1000 + 10).
	self assert: (profile samples allSatisfy: [:s | s time between: t0 and: profile stop]).
	self assert: ((profile samplesFor: Processor activeProcess) size * 100 / profile samples size) >= 80
!
testAllocationSamplesTakeNoProcessSwitch
	"The VM records allocation samples where the allocating process runs (Scheduler>>recordSample:at:, Profiler>>drainBuffer): it is neither switched away from nor are its frames flushed into Contexts at each (it was twice a sample); the timer process moves them into the ring when it comes for a CPU sample or a query."
	| t0 before d profile allocs keep |
	before := Smalltalk vm statistics.
	t0 := Time microsecondClockValue.
	"Each query is a switch: one per 50 ms of allocating (at least tens of samples, the rate bound allowing)."
	[ | t | t := Time millisecondClockValue.
	 [Time millisecondClockValue - t < 50] whileTrue: [1 to: 1000 do: [:i | keep := Array new: 1000]].
	 profile := Profiler from: t0 to: Time microsecondClockValue.
	 "the queries allocate too (ProfileSamples): those samples are theirs"
	 allocs := (profile allocationsFor: Processor activeProcess) reject: [:s | self inQuery: s].
	 allocs size < 200 and: [profile stop - t0 < 5000000]] whileTrue.
	d := Smalltalk vm statistics - before.
	self assert: allocs size >= 200.
	self assert: (allocs allSatisfy: [:s | s stack notEmpty and: [s allocatedClass == Array]]) description: [(allocs reject: [:s | s stack notEmpty and: [s allocatedClass == Array]]) asArray printString, ' (stacks: ', ((allocs reject: [:s | s stack notEmpty and: [s allocatedClass == Array]]) asArray collect: [:s | (s stack first: (s stack size min: 4)) collect: [:f | f label]]) printString, ')'].
	self assert: d processSwitches < (allocs size // 2) description: [d processSwitches printString, ' switches for ', allocs size printString, ' allocation samples and ', profile samples size printString, ' CPU samples']
!
testAllocationRateIsBounded
	"At a high allocation rate the VM samples more sparsely (Scheduler>>adaptAllocSampling:): about Profiler allocationRate samples a second at most, each weighing the power of two of allocation intervals it stands for, so the estimated bytes still match the bytes allocated."
	| p t0 t1 before d allocs keep seconds |
	p := Profiler default.
	before := Smalltalk vm statistics.
	t0 := Time microsecondClockValue.
	[Time microsecondClockValue - t0 < 400000] whileTrue: [1 to: 1000 do: [:i | keep := Array new: 1000]].
	t1 := Time microsecondClockValue.
	d := Smalltalk vm statistics - before.
	allocs := (Profiler from: t0 to: t1) allocationsFor: Processor activeProcess.
	seconds := (t1 - t0) / 1000000.0.
	"8 KB Arrays as fast as they are made: GB a second, more than allocationRate samples at the base interval (unless the machine is slow)"
	d bytesAllocated / seconds > (2 * p allocationRate * p allocationInterval) ifTrue: [
		self assert: allocs size / seconds < (2 * p allocationRate) description: [allocs size printString, ' samples in ', seconds printString, ' s'].
		self assert: (allocs anySatisfy: [:s | s weight > p allocationInterval])].
	self assert: (allocs allSatisfy: [:s | #(1 2 4 8 16 32 64 128) includes: s weight / p allocationInterval]).
	self assert: (allocs totalWeight - d bytesAllocated) abs * 4 < d bytesAllocated description: [(allocs totalWeight // 1048576) printString, ' MB estimated, ', (d bytesAllocated // 1048576) printString, ' MB allocated']
!
testInPlaceStacksAreWhole
	"A record the VM makes in place leaves out the bottom frames that the one before it has too (Scheduler>>recordSample:at:); the stacks Profiler>>drainBuffer rebuilds from them are whole: an allocation sample of an Array made d activations of allocDown:size: deep has d of them, as its size tells, and this method below them."
	| t0 profile samples keep d |
	t0 := Time microsecondClockValue.
	[1 to: 20000 do: [:i |
		d := i * 7 \\ 9 + 1.
		keep := self allocDown: d size: 1000 + (10 * d)].
	 profile := Profiler from: t0 to: Time microsecondClockValue.
	 samples := (profile allocationsFor: Processor activeProcess) select: [:s |
		s allocatedClass == Array and: [s allocationSize between: 16 + (8 * 1010) and: 16 + (8 * 1090)]].
	 samples size < 200 and: [profile stop - t0 < 5000000]] whileTrue.
	self assert: samples size >= 200.
	samples do: [:s |
		d := (s allocationSize - 16) // 8 - 1000 // 10.
		self assert: (s stack count: [:f | f method selector == #allocDown:size:]) = d description: [s printString, ': ', d printString, ' deep, stack ', (s stack collect: [:f | f label]) printString].
		s isTruncated ifFalse: [self assert: (self stackOf: s includes: #testInPlaceStacksAreWhole)]]
!
testCpuSamplesInPlace
	"CPU samples recorded in place (the default) take no switch either. Each query of the profile takes a few (the flush wakes the timer Process), so the queries come after 150 ms of CPU time, not of the clock: a loaded machine gives the VM fewer samples a millisecond."
	| p t0 c0 before d profile was |
	p := Profiler new.
	was := Profiler recordsCpuSamplesInPlace.
	Profiler recordCpuSamplesInPlace: true.
	[self withProfiler: p do: [
		before := Smalltalk vm statistics.
		t0 := Time microsecondClockValue.
		[c0 := Processor activeProcess cpuMicroseconds.
		 [self busyFor: 10.
		  Processor activeProcess cpuMicroseconds - c0 < 150000 and: [Time microsecondClockValue - t0 < 5000000]] whileTrue.
		 profile := p from: t0 to: Time microsecondClockValue.
		 profile samples size < 100 and: [profile stop - t0 < 5000000]] whileTrue.
		d := Smalltalk vm statistics - before]] ensure: [Profiler recordCpuSamplesInPlace: was].
	self assert: profile samples size >= 100.
	self assert: ((profile samplesFor: Processor activeProcess) allSatisfy: [:s | s stack notEmpty]).
	self assert: d processSwitches * 4 < profile samples size description: [d processSwitches printString, ' switches for ', profile samples size printString, ' CPU samples']
!
testAttributionToProcesses
	| a b t0 t1 cpuA cpuB profile as bs total both samples cpu run |
	t0 := Time microsecondClockValue.
	a := self fork: #factorialLoop named: 'factorials'.
	b := self fork: #floatLoop named: 'floats'.
	self sleep: 400 untilSamples: 200.
	t1 := Time microsecondClockValue.
	cpuA := a cpuMicroseconds.
	cpuB := b cpuMicroseconds.
	self stopWorkers.
	profile := Profiler from: t0 to: t1.
	total := profile samples size.
	as := profile samplesFor: a.
	bs := profile samplesFor: b.
	self assert: total >= 200.
	"of the samples not of the Processes that wake to poll for samples (see testRangeFiltering)"
	run := profile samples reject: [:s | (Array with: Processor activeProcess with: Delay timerProcess) includes: s process].
	self assert: (as size + bs size) * 100 / run size >= 85 description: [(as size + bs size) printString, ' of ', run size printString, ' samples (', total printString, ' with the polls'') are the workers''; the others: ', (self processNamesOf: (run reject: [:s | s process == a or: [s process == b]]))].
	both := (profile percentFor: a) + (profile percentFor: b).
	"Equal priorities take turns, but the OS may let the VM run less during the turns of one: of the samples of both each has the share that it has of their CPU time."
	samples := (profile percentFor: a) * 100 / both.
	cpu := cpuA * 100.0 / (cpuA + cpuB).
	self assert: (samples - cpu) abs < 20 description: ['factorials: ', samples rounded printString, '% of the samples, ', cpu rounded printString, '% of the CPU time'].
	self assert: (profile processes first: 2) asSet = (Set with: a with: b) description: ['the most sampled: ', ((profile processes first: 2) collect: [:p | p name]) printString].
	self assert: (profile processSummary first at: 2) = (profile processes first name) description: ['the summary''s first: ', (profile processSummary first at: 2) printString].
	"Right methods: the factorial worker multiplies (Integer>>*, which calls the VM's bigint export: most of its leaves) in the loop of its inject:into:, the float worker never is."
	self assert: (as count: [:s | self stackOf: s includes: #factorialLoop]) * 100 / as size >= 95 description: [(as count: [:s | self stackOf: s includes: #factorialLoop]) printString, ' of the factorial worker''s ', as size printString, ' samples are in factorialLoop'].
	self assert: (bs count: [:s | self stackOf: s includes: #floatLoop]) * 100 / bs size >= 95 description: [(bs count: [:s | self stackOf: s includes: #floatLoop]) printString, ' of the float worker''s ', bs size printString, ' samples are in floatLoop'].
	self assert: (as noneSatisfy: [:s | self stackOf: s includes: #floatLoop]) description: 'a factorial sample in floatLoop'.
	self assert: (bs noneSatisfy: [:s | self stackOf: s includes: #factorialLoop]) description: 'a float sample in factorialLoop'.
	self assert: as leaves notEmpty description: 'no leaves'.
	self assert: ((as leaves first: (5 min: as leaves size)) anySatisfy: [:assoc | #(#* #do: #inject:into: #factorialLoop) includes: assoc key method selector]) description: ['the top leaves: ', ((as leaves first: (5 min: as leaves size)) collect: [:assoc | assoc key method selector]) printString]
!
testLabels
	| t0 profile frames block method |
	t0 := Time microsecondClockValue.
	self fork: #floatLoop named: 'floats'.
	self sleep: 100 untilSamples: 50.
	self stopWorkers.
	profile := Profiler from: t0 to: Time microsecondClockValue.
	frames := Set new.
	profile samples do: [:s | frames addAll: s stack].
	method := frames detect: [:f | f isBlock not and: [f method == (ProfilerTest >> #floatLoop)]] ifNone: [nil].
	self assert: method notNil description: ['No frame of floatLoop in ', profile samples size printString, ' samples'].
	self assert: method label = 'ProfilerTest>>floatLoop'.
	block := frames detect: [:f | f isBlock and: [f method == (ProfilerTest >> #fork:named:)]] ifNone: [nil].
	self assert: block notNil.
	self assert: block label = '[] in ProfilerTest>>fork:named:'.
	self assert: block printString = block label.
	"Frames are interned: equal frames are identical."
	self assert: (Profiler last samples detect: [:s | s stack includes: method] ifNone: [nil]) notNil
!
testIdleSamplesFlagged
	| t0 profile idle |
	t0 := Time microsecondClockValue.
	"About a sample a millisecond, fewer on a loaded machine: sleep until there are 50."
	[self sleep: 50.
	 profile := Profiler from: t0 to: Time microsecondClockValue.
	 profile samples size < 50 and: [Time microsecondClockValue - t0 < 5000000]] whileTrue.
	idle := profile samples idle.
	self assert: profile samples size >= 50.
	self assert: idle size * 100 / profile samples size >= 80.
	self assert: (idle allSatisfy: [:s | s process == Processor idleProcess]).
	self assert: profile idlePercent >= 80.
	"Idle samples stay out of the call tree."
	self assert: profile tallyTree weight = profile busySamples size
!
testAllocationSamples
	| t0 p profile allocs sites |
	t0 := Time microsecondClockValue.
	p := self fork: #allocateArrays named: 'allocator'.
	self sleep: 300 untilSamples: 100.
	self stopWorkers.
	profile := Profiler from: t0 to: Time microsecondClockValue.
	allocs := profile allocationsFor: p.
	"Arrays of 1000 slots are 8 KB: hundreds of MB in 300 ms, one sample per MB."
	self assert: allocs size >= 20 description: [allocs size printString, ' allocation samples, ', (profile samplesFor: p) size printString, ' CPU samples of the allocator'].
	self assert: allocs unit = #bytes.
	"Each weighs the interval it stands for: the allocation interval, or a power of two times it at high allocation rates (testAllocationRateIsBounded)."
	self assert: (allocs allSatisfy: [:s | #(1 2 4 8 16 32 64 128) includes: s weight / Profiler default allocationInterval]).
	self assert: (allocs count: [:s | s allocatedClass == Array]) * 100 / allocs size >= 90.
	self assert: (allocs allSatisfy: [:s | s allocationSize > 0]).
	self assert: (allocs count: [:s | self stackOf: s includes: #allocateArrays]) * 100 / allocs size >= 90.
	sites := profile topAllocationSites.
	self assert: sites first allocatedClass == Array.
	self assert: sites first method == (ProfilerTest >> #allocateArrays).
	self assert: sites first process == p.
	self assert: (sites inject: 0 into: [:sum :each | sum + each bytes]) <= profile allocations totalWeight.
	self assertConsistent: profile allocationTree.
	self assert: profile allocationTree weight = profile allocations totalWeight.
	self assert: ((profile allocations groupBy: #class) at: Array) size = (profile allocations count: [:s | s allocatedClass == Array])
!
testLoopOnlyMethodSamples
	"basicNew: is a primitive, so the allocation is sampled at the loop's backward jump: the frame is back at its first bytecode but was not just activated, and the allocation is the method's, not its sender's. So are the CPU samples."
	| t0 p profile allocs cpu |
	t0 := Time microsecondClockValue.
	p := self fork: #allocateInLoop named: 'loop allocator'.
	self sleep: 200 untilSamples: 50.
	self stopWorkers.
	profile := Profiler from: t0 to: Time microsecondClockValue.
	allocs := profile allocationsFor: p.
	self assert: allocs size >= 20.
	self assert: (allocs count: [:s | s allocationSite method == (ProfilerTest >> #allocateInLoop)]) * 100 / allocs size >= 90.
	cpu := profile samplesFor: p.
	self assert: cpu size >= 20.
	self assert: (cpu count: [:s | s leaf method == (ProfilerTest >> #allocateInLoop)]) * 100 / cpu size >= 90
!
testRingWraparound
	| small ring t0 t1 profile serials |
	small := Profiler new.
	small ringBytes: (StackRing bytes: 0 depth: small maxDepth) tableBytes + 16 + 4096.
	t0 := Time microsecondClockValue.
	self withProfiler: small do: [
		"At least 150 ms and 150 records (≈1 per ms, fewer on a loaded machine): the ring of ≈50 wraps twice over."
		[self busyFor: 10.
		 (small buffer count < 150 or: [Time microsecondClockValue - t0 < 150000])
			and: [Time microsecondClockValue - t0 < 5000000]] whileTrue].
	t1 := Time microsecondClockValue.
	profile := small last.
	ring := small buffer.
	self assert: ring dataSize <= 4096.
	self assert: ring count > 100.
	self assert: ring size < ring count.
	self assert: profile samples size + profile allocations size = ring size.
	serials := ((profile samples asArray, profile allocations asArray) collect: [:s | s serial]) asSortedCollection asArray.
	"The most recent window survives, without gaps (CPU and allocation records share it)."
	self assert: serials last = (ring count - 1).
	self assert: serials first = ring firstSerial.
	self assert: serials = (serials first to: serials last) asArray.
	self assert: ((profile samples collect: [:s | s serial]) asArray = (profile samples collect: [:s | s serial]) asSortedCollection asArray).
	self assert: (profile samples allSatisfy: [:s | s time between: t0 and: t1]).
	self assert: profile samples first time > (t0 + 40000).
	"A tick can land in the loop around busyFor:, and in another Process (finalization)."
	self assert: ((profile samples select: [:s | s process == Processor activeProcess]) allSatisfy: [:s |
		s stack anySatisfy: [:f | f selector == #busyFor: or: [f selector == #testRingWraparound]]])
!
testDroppedRecordIsNotDecoded
	"The timer process may interrupt a reader that is about to decode a record, and drop the record: what starts there then is another record or the middle of one, and decodes to no sample. Here it is the byte size of an allocation sample, where a record has its flags, frame count and process."
	| ring gate waiting |
	ring := StackRing bytes: (StackRing bytes: 0 depth: 1) tableBytes + 16 + 1024 depth: 1.
	"Records of 8 bytes: record 3 starts at 24, and the ring is full."
	128 timesRepeat: [ring record: nil flags: 4].
	self assert: (ring decodeAt: 24 serial: 3 frames: ProfileFrameTable new) notNil.
	gate := Semaphore new.
	waiting := [gate wait] forkAt: Processor activePriority + 1.
	"At 0 a record of 12 bytes (one frame), then the allocation sample's 16 with its size in the last four."
	[ring record: waiting flags: 0] ensure: [waiting terminate].
	ring record: nil flags: 4 class: Object size: 16r7FFF0000.
	self deny: (ring isValidSerial: 3).
	self assert: (ring decodeAt: 24 serial: 3 frames: ProfileFrameTable new) isNil
!
testFrameIdsAreReclaimedWhenTheTableIsFull
	"The frame table holds 8192 frames. When it is full, a new frame gets the id of one that no record in the ring uses any more."
	| ring class last |
	ring := self smallRing.
	10000 timesRepeat: [ring record: nil flags: 4 class: Object new size: 8].
	self assert: ring frameCount equals: 8192.
	class := Object new.
	ring record: nil flags: 4 class: class size: 8.
	ring recordsFrom: 0 kind: #allocation frames: ProfileFrameTable new do: [:s | last := s].
	self assert: last allocatedClass == class.
	self assert: ring lostFrames equals: 0
!
testReclaimingFrameIdsKeepsTheStacksLastRecorded
	"The next sample of a process records the frames its stack still has in common with its last one by the ids they had then, also when the record of the last one is gone: those ids are not reclaimed."
	| ring frames gate waiting before after |
	ring := self smallRing.
	frames := ProfileFrameTable new.
	gate := Semaphore new.
	waiting := [gate wait] forkAt: Processor activePriority + 1.
	[ring record: waiting flags: 0.
	 ring recordsFrom: 0 kind: #cpu frames: frames do: [:s | before := s stack].
	 10000 timesRepeat: [ring record: nil flags: 4 class: Object new size: 8].
	 ring record: waiting flags: 0.
	 ring recordsFrom: 0 kind: #cpu frames: frames do: [:s | after := s stack]] ensure: [waiting terminate].
	self assert: before notEmpty.
	self assert: after = before
!
testFramesWithoutAnIdGetOneOnceIdsAreFree
	"With the frame table full of frames that records in the ring use, the frames of a new stack are recorded as unknown; the next sample of the process after those records are gone has them."
	| ring fresh frames gate waiting stack expected |
	ring := StackRing bytes: (StackRing bytes: 0 depth: 8) tableBytes + 16 + (256 * 1024) depth: 8.
	fresh := self smallRing.
	frames := ProfileFrameTable new.
	gate := Semaphore new.
	waiting := [gate wait] forkAt: Processor activePriority + 1.
	[8192 timesRepeat: [ring record: nil flags: 4 class: Object new size: 8].
	 ring record: waiting flags: 0.
	 ring recordsFrom: 0 kind: #cpu frames: frames do: [:s | stack := s stack].
	 self assert: stack notEmpty.
	 self assert: (stack allSatisfy: [:f | f == frames unknownFrame]).
	 [ring isValidSerial: 8192] whileTrue: [ring record: nil flags: 4 class: Object size: 8].
	 ring record: waiting flags: 0.
	 ring recordsFrom: 0 kind: #cpu frames: frames do: [:s | stack := s stack].
	 fresh record: waiting flags: 0.
	 fresh recordsFrom: 0 kind: #cpu frames: frames do: [:s | expected := s stack]] ensure: [waiting terminate].
	self assert: stack = expected
!
testReclaimedFrameIdsDecodeToTheirNewFrames
	"A reader keeps the stacks it decoded by their frame ids. After ids were reclaimed the same ids can be another stack: it decodes as it does from a ring that never held the first one."
	| ring fresh frames gate first others second stack expected |
	ring := self smallRing.
	fresh := self smallRing.
	frames := ProfileFrameTable new.
	gate := Semaphore new.
	first := [gate wait. 1] forkAt: Processor activePriority + 1.
	others := (1 to: 256) collect: [:i | [gate wait. 2] forkAt: Processor activePriority + 1].
	second := [gate wait. 3] forkAt: Processor activePriority + 1.
	[ring record: first flags: 0.
	 ring recordsFrom: 0 kind: #cpu frames: frames do: [:s | stack := s stack].
	 self assert: stack notEmpty.
	 "The ring keeps the last stack of a process in one of 16 places, chosen by the process: with these it has forgotten the first one's."
	 others do: [:each | ring record: each flags: 0].
	 [ring frameCount < 8192] whileTrue: [ring record: nil flags: 4 class: Object new size: 8].
	 "The block of the second process is a new frame: it gets the lowest free id, which the block of the first one had."
	 ring record: second flags: 0.
	 ring recordsFrom: 0 kind: #cpu frames: frames do: [:s | stack := s stack].
	 fresh record: second flags: 0.
	 fresh recordsFrom: 0 kind: #cpu frames: frames do: [:s | expected := s stack]]
		ensure: [
			first terminate.
			second terminate.
			others do: [:each | each terminate]].
	self assert: stack = expected
!
testInlineStacksDecodeShared
	"Each record holds its stack inline; equal stacks decode to the same Array (trees aggregate by identity)."
	| fresh profile stacks factorials compiler |
	fresh := Profiler new.
	self withProfiler: fresh do: [
		factorials := self fork: #factorialLoop named: 'factorials'.
		compiler := self fork: #compileLoop named: 'compiler'.
		self sleep: 400 untilSamples: 201.
		self stopWorkers].
	profile := fresh last.
	self assert: profile samples size > 200 description: [profile samples size printString, ' samples'].
	self assert: fresh buffer lostFrames = 0 description: [fresh buffer lostFrames printString, ' frames lost'].
	self assert: (profile samples allSatisfy: [:s | s stack allSatisfy: [:f | f method isCompiledMethod]]).
	stacks := IdentitySet new.
	profile samples do: [:s | stacks add: s stack].
	self assert: stacks size equals: (profile samples collect: [:s | s stack]) asSet size.
	"The factorial loop has few distinct stacks (the compiler's are mostly unique)."
	stacks := IdentitySet new.
	(profile samplesFor: factorials) do: [:s | stacks add: s stack].
	self assert: stacks size * 4 < (profile samplesFor: factorials) size description: [stacks size printString, ' distinct stacks in ', (profile samplesFor: factorials) size printString, ' factorial samples'].
	self assert: ((profile samplesFor: factorials) allSatisfy: [:s | self worker: s in: #factorialLoop]) description: [((profile samplesFor: factorials) reject: [:s | self worker: s in: #factorialLoop]) size printString, ' factorial samples not in factorialLoop'].
	self assert: ((profile samplesFor: compiler)
		allSatisfy: [:s | s isTruncated or: [self worker: s in: #compileLoop]]) description: [((profile samplesFor: compiler) reject: [:s | s isTruncated or: [self worker: s in: #compileLoop]]) size printString, ' compiler samples not in compileLoop'].
	self assertConsistent: profile tallyTree
!
testHistoryFitsInOneMegabyte
	| fresh seconds |
	self assert: Profiler default byteSize = (1024 * 1024).
	"Coverage depends on the stacks: measured with two busy workers at 1000 samples/s (CPU samples only: allocation samples follow the allocation rate, which grows with the VM's speed)."
	fresh := Profiler new.
	fresh allocationInterval: 1 << 40.
	self withProfiler: fresh do: [
		self fork: #factorialLoop named: 'factorials'.
		self fork: #floatLoop named: 'floats'.
		self sleep: 300 untilSamples: 200.
		self stopWorkers].
	"The ring holds dataSize / (bytes recorded per second) seconds."
	seconds := fresh buffer dataSize / (fresh buffer usedBytes / (fresh coverageMicroseconds / 1000000.0)).
	self assert: seconds >= 10 description: [seconds printString, ' s: ', fresh buffer usedBytes printString, ' bytes of ', fresh buffer count printString, ' records in ', fresh coverageMicroseconds printString, ' us']
!
testStackPrimitiveMatchesFallback
	"maxDepth > 255 makes the primitive fail, so the Smalltalk fallback runs; both must agree."
	| sem blk p a b ra rb n |
	sem := Semaphore new.
	blk := nil.
	blk := [:k | k = 0 ifTrue: [sem wait] ifFalse: [blk value: k - 1]].
	p := self fork: [blk value: 12] at: Processor activePriority + 1.
	a := Array new: 601.
	b := Array new: 129.
	ra := p profilerStackInto: a maxDepth: 300.
	rb := p profilerStackInto: b maxDepth: 64.
	self assert: ra = rb.
	n := (ra bitShift: -8) bitAnd: 255.
	self assert: n > 12.
	self assert: (ra bitAnd: 255) = 0.
	self assert: (a copyFrom: 1 to: 2 * n + 1) = (b copyFrom: 1 to: 2 * n + 1).
	self assert: ((p profilerStackInto: a maxDepth: 300) bitAnd: 255) = n.
	self assert: ((p profilerStackInto: b maxDepth: 64) bitAnd: 255) = n.
	self assert: ((p profilerStackInto: (Array new: 21) maxDepth: 10) bitAnd: 16r10000) ~= 0.
	sem signal
!
testCpuMicroseconds
	| p before t ct busy |
	p := Processor activeProcess.
	before := p cpuMicroseconds.
	"Processes are charged CPU time: on a loaded machine 20 ms of it take longer."
	t := Time millisecondClockValue.
	[p cpuMicroseconds - before < 20000 and: [Time millisecondClockValue - t < 10000]] whileTrue: [300 factorial].
	"cpuMicroseconds settles cpuTime, which lags, first."
	self assert: p cpuMicroseconds - before >= 20000.
	"cpuTime first: a switch between the two reads advances it"
	ct := p cpuTime.
	self assert: p cpuMicroseconds >= ct.
	busy := self fork: #floatLoop named: 'floats'.
	self assert: (self waitFor: [busy cpuMicroseconds > 20000] timeout: 10000).
	busy suspend.
	self assert: busy cpuMicroseconds = busy cpuTime.
	self assert: busy cpuMicroseconds > 20000
!
testOverhead
	| profiler percent bench ratios medians |
	profiler := Profiler default.
	"The time spent recording samples while the system is busy, in the best of five 100 ms windows: the OS preempting the VM only adds to it (the first window also interns the workload's stacks)."
	percent := (1 to: 5) inject: 100 into: [:best :i | | t0 cpu0 |
		t0 := Time microsecondClockValue.
		cpu0 := profiler samplerMicroseconds.
		self busyFor: 100.
		best min: (profiler samplerMicroseconds - cpu0) * 100.0 / (Time microsecondClockValue - t0)].
	self runsOnTheDefaultJit ifTrue: [self assert: percent < 1.0 description: ['sampler time ', percent printString, '%']].
	"Wall time of a short benchmark with and without the profiler: the median ratio of 100 adjacent runs in alternating order (machine load changes little within a pair; preempted runs are outliers). The best of up to three medians: about 1.01 on a loaded machine, a phase of heavier load can add 1%."
	bench := [Time microsecondsToRun: [1 to: 6 do: [:i | 300 factorial]]].
	bench value.
	medians := OrderedCollection new.
	[[medians size < 3 and: [medians isEmpty or: [medians last >= 1.02]]] whileTrue: [
		ratios := SortedCollection new.
		1 to: 100 do: [:i | | on off |
			i odd
				ifTrue: [profiler stop. off := bench value. profiler start. on := bench value]
				ifFalse: [on := bench value. profiler stop. off := bench value. profiler start].
			ratios add: on / off].
		medians add: (ratios asArray at: 51) asFloat]] ensure: [profiler start].
	self runsOnTheDefaultJit ifTrue: [self assert: medians last < 1.02 description: ['on/off wall time ratios ', medians asArray printString]]
!
testTreesConsistent
	| t0 profile root procNode |
	t0 := Time microsecondClockValue.
	self fork: #factorialLoop named: 'factorials'.
	self fork: #allocateArrays named: 'allocator'.
	self sleep: 200 untilSamples: 100.
	self stopWorkers.
	profile := Profiler from: t0 to: Time microsecondClockValue.
	root := profile tallyTree.
	self assertConsistent: root.
	self assert: root weight = profile busySamples size.
	self assert: root children notEmpty.
	self assert: (root children allSatisfy: [:n | n isProcessNode]).
	procNode := root children detect: [:n | n name = 'factorials'].
	self assert: procNode weight = (profile samplesFor: procNode process) size.
	self assert: (procNode children inject: 0 into: [:a :n | a + n weight]) <= procNode weight.
	"Children are sorted heaviest first and the leaves add up to the samples."
	root do: [:n | | ws |
		ws := n children collect: [:c | c weight].
		self assert: ws asArray = (ws asArray sort: [:x :y | x >= y])].
	self assert: (profile leaves inject: 0 into: [:a :each | a + each value]) = (profile busySamples reject: [:s | s stack isEmpty]) size.
	self assert: profile flameRoot weight = root weight.
	self assertConsistent: profile allocationTree.
	self assert: ((profile samples groupBy: #method) inject: 0 into: [:a :set | a + set size]) = profile samples size.
	self assert: ((profile samples groupBy: #process) at: procNode process) size = procNode weight
!
testRangeFiltering
	"The workers' shares are of the samples that are not of the Processes that wake to poll for samples (this one, the timer Process): on a loaded machine the poll wakes many times, and a sample due at a wakeup is the timer Process's."
	| t0 mid t1 profile early late a b both pollers earlyRun lateRun |
	t0 := Time microsecondClockValue.
	a := self fork: #factorialLoop named: 'first'.
	self sleep: 150 untilSamples: 50.
	self stopWorkers.
	mid := Time microsecondClockValue.
	b := self fork: #floatLoop named: 'second'.
	self sleep: 150 untilSamples: 50.
	self stopWorkers.
	t1 := Time microsecondClockValue.
	profile := Profiler from: t0 to: t1.
	early := profile from: t0 to: mid.
	late := profile from: mid + 1 to: t1.
	self assert: early samples size + late samples size = profile samples size.
	self assert: (early samples allSatisfy: [:s | s time <= mid]).
	self assert: (late samples allSatisfy: [:s | s time > mid]).
	self assert: early samples size >= 50 description: [early samples size printString, ' samples before mid'].
	self assert: late samples size >= 50 description: [late samples size printString, ' samples after mid'].
	pollers := Array with: Processor activeProcess with: Delay timerProcess.
	earlyRun := early samples reject: [:s | pollers includes: s process].
	lateRun := late samples reject: [:s | pollers includes: s process].
	self assert: (early samplesFor: a) size * 100 / earlyRun size >= 85 description: [(early samplesFor: a) size printString, ' of ', earlyRun size printString, ' samples before mid (', early samples size printString, ' with the polls'') are the first worker''s; the others: ', (self processNamesOf: (earlyRun reject: [:s | s process == a]))].
	self assert: (late samplesFor: b) size * 100 / lateRun size >= 85 description: [(late samplesFor: b) size printString, ' of ', lateRun size printString, ' samples after mid (', late samples size printString, ' with the polls'') are the second worker''s; the others: ', (self processNamesOf: (lateRun reject: [:s | s process == b]))].
	self assert: (early samplesFor: b) isEmpty.
	both := profile for: a.
	self assert: both process == a.
	self assert: (both samples allSatisfy: [:s | s process == a]).
	self assert: both samples size = (profile samplesFor: a) size.
	self assert: (both tallyTree children collect: [:n | n process]) asArray = (Array with: a).
	self assert: ((both from: mid + 1 to: t1) samples) isEmpty.
	self assert: (profile samples from: t0 to: mid) size = early samples size
!
testFramesAndMarks
	| profiler first records mark frame profile worst |
	profiler := Profiler default.
	first := profiler allFrames size.
	mark := Profiler mark: 'before frames'.
	self assert: mark printString equals: 'a ProfileMark(''before frames'')'.
	records := (1 to: 5) collect: [:i | | start end |
		start := Time microsecondClockValue.
		self busyFor: i * 3 untilSamples: 1.
		end := Time microsecondClockValue.
		"The active process's cpuTime lags (the VM settles it in batches), so use the wall time it ran."
		Profiler recordFrame: (FrameRecord
			start: start end: end
			processTimes: (IdentityDictionary new at: Processor activeProcess put: end - start; yourself)
			draw: 100 raster: 200 gpu: 300 gcCount: 0 gcMicros: 0
			dropped: end - start > FrameRecord budgetMicros)].
	self assert: (records collect: [:r | r number]) asArray equals: ((1 to: 5) collect: [:i | records first number + i - 1]) asArray.
	self assert: (records first marks includes: mark) description: ['The first frame, ', records first printString, ', has the marks ', records first marks printString, ', not ', mark printString, ' of ', mark time printString].
	self deny: (records last marks includes: mark) description: ['The last frame has the marks ', records last marks printString].
	self assert: (records allSatisfy: [:r | r duration > 0 and: [r processTotal <= r duration]]) description: ['Durations ', (records collect: [:r | r duration]) printString, ', of the processes ', (records collect: [:r | r processTotal]) printString].
	self assert: (records last timeFor: Processor activeProcess) > 0.
	profile := Profiler from: records second start to: records fourth end.
	self assert: (profile frames collect: [:f | f number]) asArray equals: ((records copyFrom: 2 to: 4) collect: [:f | f number]) asArray.
	worst := Profiler last frames detectMax: [:f | f duration].
	self assert: worst duration >= records last duration description: ['The longest frame took ', worst duration printString, ' us, the last one ', records last duration printString].
	self assert: (Profiler last marks includes: mark) description: [mark printString, ' is not among ', Profiler last marks size printString, ' marks'].
	frame := records third.
	self assert: ((profile frame: frame) samples allSatisfy: [:s | frame includesTime: s time]).
	self assert: (profile frame: frame) samples notEmpty description: ['No sample in ', frame printString, ' from ', frame start printString, ' to ', frame end printString, '; the profile has ', profile samples size printString, ' from ', profile start printString, ' to ', profile stop printString].
	self assert: (frame printString beginsWith: 'a FrameRecord(#') description: [frame printString].
	self assert: profiler allFrames size >= (first + 5 min: 1024) description: [profiler allFrames size printString, ' frames, ', first printString, ' before']
!
testTallyReport
	| t0 text p |
	t0 := Time microsecondClockValue.
	p := self fork: #factorialLoop named: 'factorials'.
	self sleep: 150 untilSamples: 50.
	self stopWorkers.
	text := (Profiler from: t0 to: Time microsecondClockValue) tallyString.
	#('tallies' '**Tree**' '**Leaves**' '**Memory**' '**GCs**' 'Process: (30) ' ': factorials' 'ProfilerTest>>factorialLoop' 'scavenges')
		do: [:s | self assert: (text includesSubstring: s) description: s].
	self assert: ((Profiler from: t0 to: Time microsecondClockValue) printString beginsWith: 'a Profile(''all Processes'', ').
	self assert: (Profiler last samples printString beginsWith: 'a SampleSet(')
! !
