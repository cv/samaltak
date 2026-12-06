Object subclass: #GPUTimer
	instanceVariableNames: 'fences micros records times count last measured total'
	classVariableNames: ''
	package: 'UI-Windows'!

GPUTimer comment: 'I measure the GPU time of presented frames without blocking the Compositor and without a Process of my own. The compositor notes the time just before a frame''s first submit, then submits an empty command buffer with a fence after the frame''s last one (the queue runs command buffers in order, so the fence completes when the frame''s GPU work is done) and hands me the fence, the time from the first submit to the fence''s submit, and the FrameRecord. The platform''s fence watcher stamps when the fence completed; the compositor polls me at its next ticks (poll) and I store first submit to completion into the FrameRecord (gpu:). It is an upper bound on GPU execution time (it includes queueing behind earlier frames), to about 0.2 ms. The value arrives a tick after Profiler recordFrame: (0 until then); records whose fence takes longer than 1 s are left at 0. A frame stays pending until its fence completed (inFlight: the Compositor''s backpressure), or for at most 10 s. totalMicroseconds sums the measured frames'' times: its growth over a span of wall-clock time is the GPU''s load.'!

!GPUTimer methodsFor: 'initialization'!
initialize
	fences := Array new: 8.
	micros := Array new: 8.
	records := Array new: 8.
	times := Array new: 8.
	count := 0.
	measured := 0.
	total := 0
! !

!GPUTimer methodsFor: 'accessing'!
last
	"The last measured frame's GPU µs."
	^last
!
measured
	^measured
!
isIdle
	^count = 0
!
inFlight
	"How many frames the GPU has not finished."
	^count
!
totalMicroseconds
	"The GPU time of every frame measured so far (µs): its share of a span of wall-clock time is the GPU's load (the Process Browser)."
	^total ifNil: [0]
! !

!GPUTimer methodsFor: 'running'!
start
!
stop
	1 to: count do: [:i |
		(fences at: i) release.
		fences at: i put: nil.
		records at: i put: nil].
	count := 0
!
abandon
	1 to: count do: [:i |
		fences at: i put: nil.
		records at: i put: nil].
	count := 0
!
fence: aFence submittedAt: submitMicros record: aFrameRecord
	"Compositor Process: aFence was submitted submitMicros (µs of the microsecond clock) after the frame's first submit... see poll."
	count = fences size ifTrue: [self grow].
	count := count + 1.
	fences at: count put: aFence.
	micros at: count put: submitMicros.
	records at: count put: aFrameRecord.
	times at: count put: Time microsecondClockValue
!
poll
	"Compositor Process, every tick: finish the frames whose fence completed."
	| now dst |
	count = 0 ifTrue: [^self].
	now := Time microsecondClockValue.
	dst := 0.
	1 to: count do: [:i | | fence elapsed |
		fence := fences at: i.
		elapsed := fence elapsedMicroseconds.
		(elapsed notNil or: [now - (times at: i) > 10000000])
			ifTrue: [
				(elapsed notNil and: [elapsed <= 1000000]) ifTrue: [
					| rec |
					last := (micros at: i) + elapsed.
					measured := measured + 1.
					total := self totalMicroseconds + last.
					rec := records at: i.
					rec isNil ifFalse: [rec gpu: last]].
				fence release]
			ifFalse: [
				dst := dst + 1.
				dst = i ifFalse: [
					fences at: dst put: fence.
					micros at: dst put: (micros at: i).
					records at: dst put: (records at: i).
					times at: dst put: (times at: i)]]].
	dst + 1 to: count do: [:i |
		fences at: i put: nil.
		records at: i put: nil].
	count := dst
! !

!GPUTimer methodsFor: 'private'!
grow
	| n nf nm nr nt |
	n := fences size * 2.
	nf := Array new: n.
	nm := Array new: n.
	nr := Array new: n.
	nt := Array new: n.
	nf replaceFrom: 1 to: count with: fences startingAt: 1.
	nm replaceFrom: 1 to: count with: micros startingAt: 1.
	nr replaceFrom: 1 to: count with: records startingAt: 1.
	nt replaceFrom: 1 to: count with: times startingAt: 1.
	fences := nf.
	micros := nm.
	records := nr.
	times := nt
! !
