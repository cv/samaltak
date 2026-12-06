View subclass: #WindowSwitcher
	instanceVariableNames: 'windows index'
	classVariableNames: ''
	package: 'UI-Windows'!

WindowSwitcher comment: 'I am the window switcher the InputDispatcher shows while ⌘Tab (or ⌃Tab) is held: the World''s windows front to back, one of them selected. Tab steps the selection; the dispatcher activates the selected window when the modifier is released.'!

!WindowSwitcher methodsFor: 'drawing'!
drawOn: aCanvas
	aCanvas fillRect: self localBounds color: Color paper.
	aCanvas strokeRect: self localBounds color: Color ink width: 1.
	windows doWithIndex: [:each :i |
		| on r |
		on := i = index.
		r := self inset @ (self inset + ((i - 1) * self rowHeight)) extent: (self width - (2 * self inset)) @ self rowHeight.
		on ifTrue: [aCanvas fillRect: r color: Color ink].
		aCanvas drawString: (self labelOf: each) in: ((r left + 12) @ r top corner: r right @ r bottom) font: Font ui color: (on ifTrue: [Color paper] ifFalse: [Color ink]) align: #left]
!
inset
	^6
!
labelOf: aWindow
	| t |
	t := aWindow title isNil ifTrue: ['Untitled'] ifFalse: [aWindow title].
	^aWindow isCollapsed ifTrue: [t, ' (collapsed)'] ifFalse: [t]
!
preferredExtent
	| w |
	w := 260.
	windows do: [:each | w := w max: (Font ui widthOf: (self labelOf: each)) + 40].
	^w ceiling @ ((2 * self inset) + ((windows size max: 1) * self rowHeight))
!
rowHeight
	^26
! !

!WindowSwitcher methodsFor: 'accessing'!
index
	^index
!
selected
	"The window I would switch to, or nil."
	windows isEmpty ifTrue: [^nil].
	^windows at: index
!
windows
	^windows
! !

!WindowSwitcher methodsFor: 'initialization'!
setWindows: aCollection
	windows := aCollection asArray.
	index := 1.
	bounds := 0 @ 0 extent: self preferredExtent
! !

!WindowSwitcher methodsFor: 'selecting'!
step: delta
	"Move the selection by delta, wrapping around."
	windows isEmpty ifTrue: [^self].
	index := (index - 1 + delta \\ windows size) + 1.
	self invalidate
! !

!WindowSwitcher class methodsFor: 'instance creation'!
on: aCollectionOfWindows
	^self new setWindows: aCollectionOfWindows
! !
