Object subclass: #SystemMonitorSample
	instanceVariableNames: 'time interval oldUsed oldBudget edenSize edenFill allocated scavenges scavengeMicros fullGCs fullGCMicros cpu cpuCount idle unaccounted'
	classVariableNames: ''
	package: 'Tools'!

SystemMonitorSample comment: 'I am one sample of the System Monitor: the interval (µs) ending at time, the heap gauges at time (old space in use and its budget, eden''s size and estimated fill), what happened in the interval (bytes allocated, scavenges and full GCs with their pauses) and the CPU the Processes used in it (cpu: Process, µs pairs of those that ran, the idle Process aside; unaccounted: the µs of Processes that ended and of the JIT compiling; idle: the rest).'!

!SystemMonitorSample methodsFor: 'accessing'!
time
	^time
!
interval
	^interval
!
start
	^time - interval
!
oldUsed
	^oldUsed
!
oldBudget
	^oldBudget
!
edenSize
	^edenSize
!
edenFill
	"Estimated (SystemMonitorData>>edenFillAfter:)."
	^edenFill
!
allocated
	^allocated
!
scavenges
	^scavenges
!
scavengeMicros
	^scavengeMicros
!
fullGCs
	^fullGCs
!
fullGCMicros
	^fullGCMicros
!
cpu
	"Process, µs pairs, flat."
	cpu isNil ifTrue: [^#()].
	(cpuCount isNil or: [cpuCount = cpu size]) ifTrue: [^cpu].
	^cpu copyFrom: 1 to: cpuCount
!
cpuBuffer
	^cpu
!
cpuCount
	^cpuCount ifNil: [cpu isNil ifTrue: [0] ifFalse: [cpu size]]
!
idle
	^idle
!
unaccounted
	^unaccounted
! !

!SystemMonitorSample methodsFor: 'derived'!
allocationRate
	"Bytes per second."
	^allocated * 1000000.0 / (interval max: 1)
!
gcCount
	^scavenges + fullGCs
!
gcMicros
	^scavengeMicros + fullGCMicros
!
timeFor: aProcess
	| n |
	n := self cpuCount.
	1 to: n by: 2 do: [:i | (cpu at: i) == aProcess ifTrue: [^cpu at: i + 1]].
	^0
!
processesDo: aBlock
	"aBlock value: aProcess value: µs, for each Process that ran."
	| n |
	n := self cpuCount.
	1 to: n by: 2 do: [:i | aBlock value: (cpu at: i) value: (cpu at: i + 1)]
!
busy
	"The µs the VM ran Smalltalk (not idle)."
	^interval - idle max: 0
!
vmShare
	"0..1"
	^(self busy / (interval max: 1)) asFloat min: 1.0
! !

!SystemMonitorSample methodsFor: 'private'!
setTime: t interval: dt
	time := t.
	interval := dt
!
setOld: used budget: budget edenSize: size fill: fill
	oldUsed := used.
	oldBudget := budget.
	edenSize := size.
	edenFill := fill
!
setAllocated: bytes scavenges: n micros: us fullGCs: m micros: fullUs
	allocated := bytes.
	scavenges := n.
	scavengeMicros := us.
	fullGCs := m.
	fullGCMicros := fullUs
!
setCpu: pairs idle: idleMicros unaccounted: rest
	cpu := pairs.
	cpuCount := pairs size.
	idle := idleMicros.
	unaccounted := rest
!
setCpuFrom: pairsBuffer count: pairCount idle: idleMicros unaccounted: rest
	| oldCount |
	oldCount := cpuCount ifNil: [cpu isNil ifTrue: [0] ifFalse: [cpu size]].
	pairCount = 0
		ifTrue: [
			cpu isNil ifFalse: [
				1 to: oldCount do: [:i | cpu at: i put: nil]].
			cpuCount := 0]
		ifFalse: [
			(cpu isNil or: [cpu size < pairCount]) ifTrue: [
				cpu := Array new: (pairCount max: 8).
				oldCount := 0].
			1 to: pairCount do: [:i | cpu at: i put: (pairsBuffer at: i)].
			pairCount + 1 to: oldCount do: [:i | cpu at: i put: nil].
			cpuCount := pairCount].
	idle := idleMicros.
	unaccounted := rest
! !
