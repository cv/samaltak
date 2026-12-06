Object subclass: #Delay
	instanceVariableNames: 'delayDuration resumptionTime delaySemaphore scheduled'
	classVariableNames: 'AccessProtect DrainActions DrainDelays PendingActions PendingCount PendingDelays SampleHook SavedDelays SuspendedDelays TimerProcess TimingSemaphore'
	package: 'Kernel-Processes'!

Delay comment: 'I suspend the active process for delayDuration milliseconds: (Delay forMilliseconds: 100) wait.

Waiting delays are kept, sorted by resumptionTime (millisecond clock), in SuspendedDelays, which only the timer process (''timer interrupt watcher'', priority 80) touches; it also runs the profiler''s sampleHook after each wakeup. (Time slicing is the VM''s: ProcessorScheduler>>startTimeSlicer.) A waiting process queues a request (under AccessProtect) and signals TimingSemaphore; the timer process applies the requests, signals the delays that are due, and asks the VM (primitive signalAtMilliseconds) to signal TimingSemaphore when the next one is due. Across snapshots the remaining times are saved and the timer is re-armed (shutDown / startUp).'!

!Delay methodsFor: 'initialization'!
setDelay: milliseconds
	delayDuration := milliseconds
! !

!Delay methodsFor: 'accessing'!
delayDuration
	^delayDuration
!
resumptionTime
	^resumptionTime
!
resumptionTime: anInteger
	resumptionTime := anInteger
! !

!Delay methodsFor: 'delaying'!
wait
	"Suspend the active process for my duration."
	delaySemaphore := Semaphore new.
	resumptionTime := Time millisecondClockValue + delayDuration.
	self schedule.
	[delaySemaphore wait] ifCurtailed: [self unschedule]
! !

!Delay methodsFor: 'signalling'!
signal: anObject
	"Without waiting: send anObject #signal from the timer process when my duration has passed (a Semaphore, or any object answering signal, which must be quick and must not wait). cancel prevents it."
	delaySemaphore := anObject.
	resumptionTime := Time millisecondClockValue + delayDuration.
	self schedule
!
signal: anObject after: milliseconds
	"Reuse me to signal anObject after milliseconds."
	delayDuration := milliseconds rounded.
	delaySemaphore := anObject.
	resumptionTime := Time millisecondClockValue + delayDuration.
	self schedule
!
cancel
	scheduled == true ifTrue: [
		scheduled := false.
		self unschedule]
! !

!Delay methodsFor: 'testing'!
isExpired
	^resumptionTime notNil and: [Time millisecondClockValue >= resumptionTime]
! !

!Delay methodsFor: 'private'!
schedule
	scheduled := true.
	self class request: #schedule for: self
!
unschedule
	scheduled := false.
	self class request: #unschedule for: self
!
signalWaitingProcess
	"The timer process found me due."
	scheduled := false.
	delaySemaphore class == Semaphore ifTrue: [^delaySemaphore signal].
	[delaySemaphore signal] on: Error do: [:e | e return: nil]
! !

!Delay methodsFor: 'printing'!
printOn: aStream
	aStream nextPutAll: 'a Delay('; print: delayDuration; nextPutAll: ' ms)'
! !

!Delay class methodsFor: 'instance creation'!
forMilliseconds: milliseconds
	^self new setDelay: milliseconds rounded
!
forSeconds: seconds
	^self forMilliseconds: seconds * 1000
!
forDuration: milliseconds
	^self forMilliseconds: milliseconds
! !

!Delay class methodsFor: 'class initialization'!
initialize
	AccessProtect := Semaphore forMutualExclusion.
	self initPendingBuffers.
	SuspendedDelays := OrderedCollection new.
	TimingSemaphore := Semaphore new
!
initPendingBuffers
	PendingActions := Array new: 32.
	PendingDelays := Array new: 32.
	DrainActions := Array new: 32.
	DrainDelays := Array new: 32.
	PendingCount := 0
!
growPendingBuffers
	| n newActions newDelays |
	n := PendingActions size * 2.
	newActions := Array new: n.
	newActions replaceFrom: 1 to: PendingCount with: PendingActions startingAt: 1.
	newDelays := Array new: n.
	newDelays replaceFrom: 1 to: PendingCount with: PendingDelays startingAt: 1.
	PendingActions := newActions.
	PendingDelays := newDelays
! !

!Delay class methodsFor: 'timer process'!
startTimerEventLoop
	"Start (or restart) the timer process."
	TimerProcess isNil ifFalse: [TimerProcess terminate].
	TimerProcess := [[true] whileTrue: [
		TimingSemaphore wait.
		self handleTimerEvent.
		SampleHook isNil ifFalse: [SampleHook value]]] newProcess.
	TimerProcess priority: Processor timingPriority; name: 'timer interrupt watcher'.
	TimerProcess resume
!
timingSemaphore
	"The Semaphore my process waits on (the VM's timer semaphore). The profiler has the VM signal it for sampler ticks too."
	^TimingSemaphore
!
sampleHook: aBlockOrNil
	"A block my process evaluates after each wakeup (the profiler records its samples there: sampling is timer-interrupt-driven). It must be quick and must not wait."
	SampleHook := aBlockOrNil
!
sampleHook
	^SampleHook
!
timerProcess
	^TimerProcess
!
request: aSymbol for: aDelay
	AccessProtect wait.
	PendingCount isNil ifTrue: [self initPendingBuffers].
	PendingCount = PendingActions size ifTrue: [self growPendingBuffers].
	PendingCount := PendingCount + 1.
	PendingActions at: PendingCount put: aSymbol.
	PendingDelays at: PendingCount put: aDelay.
	AccessProtect signal.
	TimingSemaphore signal
!
insertDelay: aDelay
	| rt n i |
	self removeDelay: aDelay.
	rt := aDelay resumptionTime.
	n := SuspendedDelays size.
	i := 1.
	[i <= n and: [(SuspendedDelays at: i) resumptionTime <= rt]] whileTrue: [i := i + 1].
	i > n
		ifTrue: [SuspendedDelays addLast: aDelay]
		ifFalse: [SuspendedDelays add: aDelay beforeIndex: i]
!
removeDelay: aDelay
	1 to: SuspendedDelays size do: [:i |
		(SuspendedDelays at: i) == aDelay ifTrue: [
			SuspendedDelays removeIndex: i.
			^self]]
!
handleTimerEvent
	"Run in the timer process: apply pending requests, signal due delays, re-arm the VM timer for the next delay."
	| count actions delays now |
	(PendingCount notNil and: [PendingCount > 0]) ifTrue: [
		AccessProtect wait.
		count := PendingCount.
		actions := PendingActions.
		delays := PendingDelays.
		PendingActions := DrainActions.
		PendingDelays := DrainDelays.
		DrainActions := actions.
		DrainDelays := delays.
		PendingCount := 0.
		AccessProtect signal.
		1 to: count do: [:i | | delay |
			delay := delays at: i.
			delays at: i put: nil.
			(actions at: i) == #schedule
				ifTrue: [self insertDelay: delay]
				ifFalse: [self removeDelay: delay]]].
	now := Time millisecondClockValue.
	[SuspendedDelays notEmpty and: [SuspendedDelays first resumptionTime <= now]]
		whileTrue: [SuspendedDelays removeFirst signalWaitingProcess].
	SuspendedDelays isEmpty ifFalse: [self primSignal: TimingSemaphore atMilliseconds: SuspendedDelays first resumptionTime]
!
primSignal: aSemaphore atMilliseconds: millisecondClockValue
	"Ask the VM to signal aSemaphore when the millisecond clock reaches millisecondClockValue (nil cancels)."
	<primitive: 'signalAtMilliseconds'>
	^self primitiveFailed
! !

!Delay class methodsFor: 'snapshots'!
shutDown
	"Before a snapshot: set the waiting delays aside with relative resumption times, since the millisecond clock restarts."
	| now |
	self primSignal: nil atMilliseconds: 0.
	now := Time millisecondClockValue.
	SavedDelays := SuspendedDelays asArray.
	SavedDelays do: [:d | d resumptionTime: d resumptionTime - now].
	SuspendedDelays := OrderedCollection new
!
startUp
	"After a snapshot was written or resumed: put the waiting delays back with absolute times and re-arm the timer."
	| now |
	SavedDelays isNil ifTrue: [^self].
	now := Time millisecondClockValue.
	SavedDelays do: [:d |
		d resumptionTime: d resumptionTime + now.
		self insertDelay: d].
	SavedDelays := nil.
	TimingSemaphore signal
! !
