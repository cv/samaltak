ScrollPane subclass: #AgentTranscriptPane
	instanceVariableNames: 'resizeAnchor'
	classVariableNames: ''
	package: 'UI-Agent'!

AgentTranscriptPane comment: 'I am the transcript viewport. I keep the end or the top visible text line in place when resized.'!

!AgentTranscriptPane methodsFor: 'layout'!
bounds: aRectangle
	| atEnd oldContentExtent widthChanged |
	(content isNil or: [self bounds extent = aRectangle extent]) ifTrue: [^super bounds: aRectangle].
	atEnd := self scrollOffset + self scrollVisible >= self scrollTotal.
	resizeAnchor := atEnd
		ifTrue: [nil]
		ifFalse: [resizeAnchor ifNil: [self topLineAnchor]].
	widthChanged := self width ~= aRectangle width.
	oldContentExtent := content bounds extent.
	super bounds: aRectangle.
	"The bar can appear or disappear while the content extent stays the same."
	(widthChanged and: [content bounds extent = oldContentExtent]) ifTrue: [content layout].
	atEnd ifTrue: [^super scrollOffset: self scrollTotal].
	resizeAnchor ifNotNil: [super scrollOffset: (self offsetForAnchor: resizeAnchor)]
!
topLineAnchor
	"Save the logical start of the first visible row and its y relative to the viewport."
	| top bottom fallback |
	top := self scrollOffset.
	bottom := top + self scrollVisible.
	content children do: [:view | | box layout |
		box := view bounds.
		(box bottom > top and: [box top < bottom]) ifTrue: [
			fallback ifNil: [fallback := {view. nil. box top - top}].
			layout := view textLayout.
			(layout rowCount = 0 and: [box top <= top]) ifTrue: [^fallback].
			1 to: layout rowCount do: [:r | | y |
				y := box top + (layout rowOrigin: r) y.
				(y < bottom and: [y + (layout fontOfRow: r) lineHeight > top]) ifTrue: [
					^{view. layout rowStart: r. y - top}]]]].
	^fallback
!
offsetForAnchor: anchor
	| view position y layout row |
	view := anchor first.
	position := anchor second.
	y := view bounds top.
	position ifNotNil: [
		layout := view textLayout.
		layout rowCount > 0 ifTrue: [
			row := 1.
			[row < layout rowCount and: [(layout rowStart: row + 1) <= position]] whileTrue: [row := row + 1].
			y := y + (layout rowOrigin: row) y]].
	^y - anchor third
! !

!AgentTranscriptPane methodsFor: 'scrolling'!
scrollOffset: points
	self clearResizeAnchor.
	^super scrollOffset: points
!
clearResizeAnchor
	resizeAnchor := nil
! !
