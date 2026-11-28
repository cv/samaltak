InputDispatcher subclass: #InputDispatcherTestProbe
	instanceVariableNames: ''
	classVariableNames: 'NextSnapshotProcess'
	package: 'Tests-UI-Windows'!

!InputDispatcherTestProbe class methodsFor: 'testing'!
resumeOnNextSnapshot: aProcess
	NextSnapshotProcess := aProcess
!
running
	| snapshot process |
	snapshot := super running.
	process := NextSnapshotProcess.
	NextSnapshotProcess := nil.
	process isNil ifFalse: [process resume].
	^snapshot
! !

!InputDispatcherTestProbe methodsFor: 'running'!
run
	"No host window or event reader is needed."
	^self
!
windowId
	^nil
! !

TestCase subclass: #InputDispatcherTest
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'Tests-UI-Windows'!

!InputDispatcherTest methodsFor: 'tests'!
testOverlappingStopsDoNotLeaveAStoppedDispatcherRegistered
	| previous first second other done failure |
	previous := InputDispatcher running.
	first := InputDispatcherTestProbe world: World new.
	second := InputDispatcherTestProbe world: World new.
	[first start.
	 second start.
	 done := Semaphore new.
	 other := [[
		[second stop] on: Error do: [:e | failure := e messageText. e return: nil]]
		ensure: [done signal]] newProcess.
	 other priority: Processor activePriority + 1.
	 "The second stop preempts the first after it takes its snapshot."
	 InputDispatcherTestProbe resumeOnNextSnapshot: other.
	 first stop.
	 self deny: (done waitTimeoutMSecs: 1000).
	 self assert: failure isNil description: [failure].
	 self assert: InputDispatcher running equals: previous]
		ensure: [
			InputDispatcherTestProbe resumeOnNextSnapshot: nil.
			other isNil ifFalse: [other terminate].
			first abandon.
			second abandon.
			DisplayWindow inputSemaphoreIndex: (previous isEmpty ifTrue: [0] ifFalse: [previous last semaphoreIndex])]
! !
