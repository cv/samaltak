Widget subclass: #SlideDeck
	instanceVariableNames: 'slides index fonts footer'
	classVariableNames: ''
	package: 'BenchSlides'!

SlideDeck comment: 'I show slides one at a time, a 1280 × 720 design scaled to fit me and centered. slides answers selectors, which I send with a SlidePainter to draw each slide; footer is the text at the bottom left. → space, page down or a click go on; ← or page up go back; home and end go to the first and the last.'!

!SlideDeck methodsFor: 'initialization'!
initialize
	super initialize.
	index := 1.
	fonts := Dictionary new.
	footer := ''
! !

!SlideDeck methodsFor: 'accessing'!
slides: anObject
	"anObject answers slideSelectors and understands each of them with a SlidePainter."
	slides := anObject.
	self invalidate
!
footer: aString
	footer := aString.
	self invalidate
!
index
	^index
!
size
	^slides slideSelectors size
!
goTo: anInteger
	| i |
	i := (anInteger max: 1) min: self size.
	i = index ifTrue: [^false].
	index := i.
	self invalidate.
	^true
!
preferredExtent
	^1280 @ 720
!
wantsKeyboardFocus
	^true
! !

!SlideDeck methodsFor: 'drawing'!
drawSelfOn: aCanvas
	| s origin painter |
	aCanvas fillRect: (0 @ 0 extent: self width @ self height) color: (Color hex: 16r101010).
	s := (self width / 1280) min: (self height / 720).
	origin := ((self width - (1280 * s)) / 2) @ ((self height - (720 * s)) / 2).
	painter := SlidePainter on: aCanvas scale: s origin: origin fonts: fonts.
	painter fill: (0 @ 0 extent: 1280 @ 720) color: painter background.
	slides perform: (slides slideSelectors at: index) with: painter.
	self drawChromeOn: painter
!
drawChromeOn: p
	| f |
	f := p font: 14 bold: false.
	p text: footer left: 64 middle: 690 font: f color: p faint.
	p text: index printString, ' / ', self size printString right: 1216 middle: 690 font: f color: p faint.
	p fill: (0 @ 716 extent: 1280 * index / self size @ 4) color: (p accent alpha: 0.6)
! !

!SlideDeck methodsFor: 'events'!
keyDown: anEvent
	| key |
	key := anEvent key.
	(#(#right #down #space #pageDown #return) includes: key) ifTrue: [self goTo: index + 1. ^true].
	(#(#left #up #pageUp #backspace) includes: key) ifTrue: [self goTo: index - 1. ^true].
	key == #home ifTrue: [self goTo: 1. ^true].
	key == #end ifTrue: [self goTo: self size. ^true].
	^super keyDown: anEvent
!
mouseDown: anEvent
	self focus.
	self goTo: index + 1.
	^true
! !

!SlideDeck methodsFor: 'remote control'!
remoteRole
	^#slides
!
remoteState
	^Array with: 'slide=', index printString, '/', self size printString
! !
