TestCase subclass: #BenchSlidesTest
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'BenchSlides'!

BenchSlidesTest comment: 'Every slide draws, at the design size and scaled; goTo: stays within the deck.

	bin/samaltak test apps/BenchSlides'!

!BenchSlidesTest methodsFor: 'tests'!
testEverySlideDraws
	| deck |
	deck := SlideDeck new.
	deck slides: BenchSlides new.
	(Array with: 1280 @ 720 with: 900 @ 700) do: [:extent |
		deck extent: extent.
		1 to: deck size do: [:i |
			deck goTo: i.
			deck drawOn: (Canvas extent: extent scale: 1)]].
	self assert: deck index equals: deck size
!
testNavigation
	| deck |
	deck := SlideDeck new.
	deck slides: BenchSlides new.
	self assert: deck index equals: 1.
	deck goTo: 2.
	self assert: deck index equals: 2.
	deck goTo: 0.
	self assert: deck index equals: 1.
	deck goTo: 99.
	self assert: deck index equals: deck size
! !
