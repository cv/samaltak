Application subclass: #BenchSlidesApp
	instanceVariableNames: 'deck'
	classVariableNames: ''
	package: 'BenchSlides'!

BenchSlidesApp comment: 'I present the ARM64 benchmark results of 2026-11-28, Samaltak against Pharo 12 and 14, as slides (BenchSlides in a SlideDeck). → or a click goes on, ← back; the window can be resized, the slides scale with it.

	bin/samaltak run apps/BenchSlides'!

!BenchSlidesApp methodsFor: 'accessing'!
title
	^'Samaltak vs Pharo · ARM64'
!
content
	deck isNil ifTrue: [
		deck := SlideDeck new.
		deck slides: BenchSlides new.
		deck footer: 'Samaltak vs Pharo · ARM64 · 2026-11-28'].
	^deck
!
deck
	^deck
!
isResizable
	^true
!
minimumExtent
	^640 @ 360
!
backgroundColor
	^Color hex: 16r191919
! !

!BenchSlidesApp methodsFor: 'hooks'!
started
	window do: [deck focus]
! !
