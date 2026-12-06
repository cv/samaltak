Object subclass: #Theme
	instanceVariableNames: 'name colors fonts metrics syntax terminal'
	classVariableNames: 'Current Watcher'
	package: 'UI-Widgets'!

Theme comment: 'I am the look of the widgets: named colors, fonts and metrics. "Theme current" is the Blue Book theme with pi-orb typography (prototypes/1-classic/themes/blue-book.css, types/pi-orb.css): black on white, 1-point black rules, inversion for selection, ultramarine as the only accent.

	Theme current color: #ink3.
	Theme current font: #code.
	Theme current metric: #rowHeight.

Widgets ask me instead of hard-coding values, so a theme switch is "Theme current: aTheme" followed by a redraw. Fonts are created lazily, and again for another Font deviceScale. The current theme publishes its accent and inks as Color''s named colors, which the window system''s chrome draws with.

Where the system shows its windows light or dark (macOS), the Blue Book follows it: blueBookDark is white on near-black. Checked once a second; --theme blue-book keeps the light one. A desktop''s own theme (OmarchyTheme) replaces both.

Change me while the system runs: when a method of mine (or Color''s) is accepted, the current theme defines its colors and metrics again (refresh) and every window redraws (SystemChanges).'!

!Theme methodsFor: 'initialization'!
setName: aString
	name := aString.
	colors := IdentityDictionary new.
	fonts := IdentityDictionary new.
	metrics := IdentityDictionary new
!
initializeBlueBook
	| ultra |
	ultra := Color hex: 16r1B3A8C.
	colors
		at: #ink put: Color black;
		at: #ink2 put: (Color hex: 16r3A3A3A);
		at: #ink3 put: (Color hex: 16r6B6B6B);
		at: #ink4 put: (Color hex: 16rA6A6A6);
		at: #hair put: (Color hex: 16rC9C9C9);
		at: #paper put: Color white;
		at: #rule put: Color black;
		at: #ultramarine put: ultra;
		at: #accentSoft put: (ultra alpha: 0.12);
		at: #textSelection put: (ultra alpha: 0.22);
		at: #textSelectionInactive put: (Color black alpha: 0.07);
		at: #busySoft put: (ultra alpha: 0.10);
		at: #wash put: (Color black alpha: 0.06);
		at: #inverseMuted put: (Color white alpha: 0.7);
		at: #inverseKey put: (Color white alpha: 0.75);
		at: #comment put: (Color hex: 16r5E5E5E);
		at: #l0 put: Color black;
		at: #l1 put: ultra;
		at: #l2 put: (Color hex: 16r4A63A6);
		at: #l3 put: (Color hex: 16r7D8FBF);
		at: #l4 put: (Color hex: 16rB4BDD8);
		at: #l5 put: (Color hex: 16rDDE1EC);
		at: #shadow put: Color black;
		at: #desk put: Color white;
		at: #deskDots put: Color black.
	metrics
		at: #rowHeight put: 19;
		at: #groupRowHeight put: 20;
		at: #listPaddingX put: 8;
		at: #listPaddingY put: 1;
		at: #paneHeaderHeight put: 20;
		at: #paneHeaderPaddingX put: 8;
		at: #statusBarHeight put: 20;
		at: #statusBarPaddingX put: 8;
		at: #buttonHeight put: 20;
		at: #buttonPaddingX put: 10;
		at: #segmentHeight put: 18;
		at: #segmentBarPadding put: 3;
		at: #tabHeight put: 20;
		at: #tabPaddingX put: 10;
		at: #editorPaddingX put: 12;
		at: #editorPaddingY put: 7;
		at: #tabWidth put: 4;
		at: #scrollBarWidth put: 11;
		at: #splitterThickness put: 4;
		at: #menuItemHeight put: 21;
		at: #menuPaddingX put: 12;
		at: #menuTitleHeight put: 21;
		at: #menuMinWidth put: 210;
		at: #toastPaddingX put: 12;
		at: #toastPaddingY put: 7;
		at: #shadowOffset put: 2;
		at: #caretWidth put: 1.5;
		at: #caretBlinkMs put: 530;
		at: #glideMs put: 100;
		at: #fadeMs put: 120;
		at: #flashMs put: 90
!
initializeBlueBookDark
	"The Blue Book at night, over initializeBlueBook: white on near-black, the rules white, a lighter ultramarine."
	| ultra ink paper |
	ultra := Color hex: 16r8AA4F0.
	ink := Color hex: 16rF2F2F2.
	paper := Color hex: 16r1E1E1E.
	colors
		at: #ink put: ink;
		at: #ink2 put: (Color hex: 16rC8C8C8);
		at: #ink3 put: (Color hex: 16r9A9A9A);
		at: #ink4 put: (Color hex: 16r666666);
		at: #hair put: (Color hex: 16r3C3C3C);
		at: #paper put: paper;
		at: #rule put: ink;
		at: #ultramarine put: ultra;
		at: #accentSoft put: (ultra alpha: 0.18);
		at: #textSelection put: (ultra alpha: 0.32);
		at: #textSelectionInactive put: (ink alpha: 0.1);
		at: #busySoft put: (ultra alpha: 0.14);
		at: #wash put: (ink alpha: 0.08);
		at: #inverseMuted put: (paper alpha: 0.7);
		at: #inverseKey put: (paper alpha: 0.75);
		at: #comment put: (Color hex: 16rA0A0A0);
		at: #l0 put: ink;
		at: #l1 put: ultra;
		at: #l2 put: (ultra mixed: 0.3 with: paper);
		at: #l3 put: (ultra mixed: 0.5 with: paper);
		at: #l4 put: (ultra mixed: 0.7 with: paper);
		at: #l5 put: (ultra mixed: 0.85 with: paper);
		at: #shadow put: Color black;
		at: #desk put: paper;
		at: #deskDots put: (Color hex: 16r5A5A5A)
! !

!Theme methodsFor: 'refreshing'!
refresh
	"My definition changed: define my colors and metrics again (fonts are kept), forget the syntax styles and publish the palette."
	self initializeBlueBook.
	self isDark ifTrue: [self initializeBlueBookDark].
	syntax := nil.
	terminal := nil.
	self publishPalette
!
publishPalette
	"Make my colors Color's named colors where both have the name, and my window chrome colors (#tab ...) and chrome style the windows's (the window system's chrome draws with those)."
	| named |
	named := Color namedColors.
	colors keysAndValuesDo: [:key :color |
		((named includesKey: key) or: [self class chromeColorNames includes: key]) ifTrue: [Color named: key put: color]].
	"Bars draw on Color panel: mine, or my paper where I have none (a theme built on the Blue Book's colors)."
	Color named: #panel put: self panel.
	Window chromeStyle: self chromeStyle
! !

!Theme methodsFor: 'accessing'!
name
	^name
!
isDark
	^name = 'blue-book-dark'
!
color: aSymbol
	^(colors atOrNil: aSymbol) ifNil: [Color named: aSymbol]
!
color: aSymbol put: aColor
	colors at: aSymbol put: aColor.
	syntax := nil
!
metric: aSymbol
	^metrics at: aSymbol
!
metric: aSymbol put: aNumber
	metrics at: aSymbol put: aNumber
!
font: aSymbol
	"Answer a font by role: the standard ones (ui uiBold uiItalic code codeBold codeItalic header title small smallItalic) and the theme's own sizes (button buttonBold menuKey mono11 codeSmall codeSmallBold toast chip readout)."
	| font |
	font := fonts atOrNil: aSymbol.
	(font isNil or: [font scale ~= Font deviceScale]) ifTrue: [font := fonts at: aSymbol put: (self makeFont: aSymbol)].
	^font
!
makeFont: aSymbol
	| spec font |
	spec := self extraFontSpecs detect: [:each | each first == aSymbol] ifNone: [nil].
	spec isNil ifTrue: [^Font named: aSymbol].
	font := Font faceNamed: (spec at: 2) size: (spec at: 3).
	font lineHeight: (spec at: 4).
	^font
!
extraFontSpecs
	"name, face, pixel size, line height (prototype CSS: .btn 12.5px, .menu-item .k 12.5px, statusbar .mono 11px, debugger stack 12.5px mono)"
	^#(
		#(#button 'IosevkaEtoile-Regular' 12.5 16)
		#(#buttonBold 'IosevkaEtoile-Bold' 12.5 16)
		#(#menuKey 'IosevkaEtoile-Regular' 12.5 16)
		#(#mono11 'JetBrainsMono-Regular' 11 14)
		#(#codeSmall 'JetBrainsMono-Regular' 12.5 18)
		#(#codeSmallBold 'JetBrainsMono-Bold' 12.5 18)
		#(#toast 'IosevkaEtoile-Italic' 13 17)
		#(#chip 'JetBrainsMono-Bold' 10 12)
		#(#readout 'IosevkaEtoile-Bold' 17 20))
!
reset
	"Forget the fonts (after Font deviceScale: changed)."
	fonts := IdentityDictionary new.
	syntax := nil
!
prepareFonts
	"Create the theme's own fonts and rasterize their ASCII glyphs into the atlas (stage 2), so the first menu or button does not stall."
	| chars |
	chars := Font prerasterizedCharacters.
	self extraFontSpecs do: [:spec | (self font: spec first) prerasterize: chars].
	self buildSyntaxStyles
!
invertsSelection
	"Is a selected row drawn inverted on the ink (Blue Book), or as it is on selectionColor (Haiku's gray bar)?"
	^(colors includesKey: #selection) not
!
applyFonts
	"Draw the standard faces in themselves (a theme may draw them in its own: HaikuTheme); when that changes them, rasterize the standard fonts' ASCII again."
	| substituted |
	substituted := Font standardSpecs select: [:spec | Font substitutes includesKey: (spec at: 2)].
	substituted do: [:spec | Font substituteFace: (spec at: 2) with: nil].
	fonts := IdentityDictionary new.
	syntax := nil.
	substituted isEmpty ifFalse: [self prerasterizeStandardFonts]
!
prerasterizeStandardFonts
	"Put the standard fonts' ASCII glyphs into the atlas again (their faces changed), so the first redraw does not stall."
	| chars |
	chars := Font prerasterizedCharacters.
	Font standardFonts do: [:font | font prerasterize: chars]
!
isBevelled
	"Do buttons draw raised bevels (the Haiku theme) instead of Blue Book rules?"
	^(metrics at: #bevel ifAbsent: [0]) > 0
!
chromeStyle
	^self isBevelled ifTrue: [#tab] ifFalse: [#classic]
! !

!Theme methodsFor: 'colors'!
ink
	^self color: #ink
!
paper
	^self color: #paper
!
rule
	^self color: #rule
!
ultramarine
	^self color: #ultramarine
!
muted
	^self color: #ink3
!
layerColor: anInteger
	^self color: (#(#l0 #l1 #l2 #l3 #l4 #l5) at: ((anInteger max: 0) min: 5) + 1)
!
ansiColors
	"The 16 ANSI colors of the Terminal (kept until my colors change)."
	^terminal ifNil: [terminal := self terminalPalette]
!
terminalPalette
	"The 16 ANSI colors: tuned for black on white with ultramarine as blue."
	^#(16r000000 16rB3261E 16r2E7D32 16r8A6A00 16r1B3A8C 16r8E3B8E 16r1E7A84 16rB8B8B8
		16r6B6B6B 16rD7372C 16r3C9A46 16rB08A00 16r4A63A6 16rB052B0 16r2A9AA8 16rFFFFFF) collect: [:hex | Color hex: hex]
!
panel
	"The background of controls and bars (pane headers, status bars, menus, buttons); paper where a theme has none."
	^colors at: #panel ifAbsent: [self paper]
!
selectionColor
	"The bar under a list's selected row: the ink (its row drawn inverted), or a theme's #selection."
	^colors at: #selection ifAbsent: [self ink]
! !

!Theme methodsFor: 'syntax'!
syntaxStyleFor: aTokenType
	"Answer {font. color} for a Scanner highlight type (Blue Book: comments italic grey, keywords bold, globals ultramarine, pseudo-variables italic, return bold ultramarine)."
	syntax isNil ifTrue: [syntax := self buildSyntaxStyles].
	^syntax at: aTokenType ifAbsent: [syntax at: #identifier]
!
buildSyntaxStyles
	| d plain |
	d := IdentityDictionary new.
	plain := Array with: (self font: #code) with: self ink.
	#(#identifier #string #symbol #number #character #binary #assignment #punctuation #literalArrayStart #error)
		do: [:each | d at: each put: plain].
	d at: #comment put: (Array with: (self font: #codeItalic) with: (self color: #comment)).
	d at: #keyword put: (Array with: (self font: #codeBold) with: self ink).
	d at: #global put: (Array with: (self font: #code) with: self ultramarine).
	#(#self #super #true #false #nil #thisContext)
		do: [:each | d at: each put: (Array with: (self font: #codeItalic) with: self ink)].
	d at: #return put: (Array with: (self font: #codeBold) with: self ultramarine).
	d at: #pattern put: (Array with: (self font: #codeBold) with: self ink).
	^d
! !

!Theme class methodsFor: 'instance creation'!
blueBook
	^self new setName: 'blue-book'; initializeBlueBook; yourself
!
haiku
	"Haiku's look (BeOS's heir): gray bevelled panels, the yellow window tab, the blue desk, Noto Sans."
	^HaikuTheme new setName: 'haiku'; initializeHaiku; yourself
!
blueBookDark
	^self new setName: 'blue-book-dark'; initializeBlueBook; initializeBlueBookDark; yourself
! !

!Theme class methodsFor: 'class initialization'!
initialize
	Smalltalk addStage2Step: [
		Current := nil.
		Smalltalk isRuntimeImage ifFalse: [self current prepareFonts]] named: 'Widget fonts'.
	SystemChanges subscribe: #Theme do: [:change |
		((change affects: Theme) or: [change affects: Color]) ifTrue: [self themeChanged]].
	Smalltalk addToStartUpList: self
! !

!Theme class methodsFor: 'system appearance'!
followsSystem
	"Whether this image follows the system's light or dark appearance: with a display, not running tests, not told otherwise (--theme blue-book)."
	(Smalltalk argumentAfter: '--theme') = 'blue-book' ifTrue: [^false].
	^(Smalltalk isHeadless or: [Smalltalk vm arguments includes: '--test']) not
!
followSystemAppearance
	"While the Blue Book is current (no desktop theme replaced it), be its light or its dark one as the system shows its windows; every window redraws when that changes."
	| dark |
	(Current isNil or: [Current class == Theme]) ifFalse: [^self].
	dark := World systemAppearance.
	dark isNil ifTrue: [^self].
	dark := dark == #dark.
	dark = self current isDark ifTrue: [^self].
	Current := dark ifTrue: [self blueBookDark] ifFalse: [self blueBook].
	Current publishPalette.
	World restyleAll
!
startWatching
	(Watcher notNil and: [Watcher isTerminated not]) ifTrue: [^self].
	Watcher := [[(Delay forSeconds: 1) wait. [self followSystemAppearance] on: Error do: [:e | e return: nil]] repeat] newProcess.
	Watcher priority: Processor userBackgroundPriority; name: 'System appearance watcher'.
	Watcher resume
!
stopWatching
	Watcher isNil ifFalse: [Watcher terminate. Watcher := nil]
! !

!Theme class methodsFor: 'system startup'!
startUp: resuming
	"Every start: follow the system's appearance where it is wanted."
	self followsSystem
		ifTrue: [[self followSystemAppearance] on: Error do: [:e | e return: nil]. self startWatching]
		ifFalse: [self stopWatching]
! !

!Theme class methodsFor: 'current'!
current
	^Current ifNil: [Current := self blueBook]
!
current: aTheme
	Current := aTheme
!
themeChanged
	"My methods or Color's changed: the current theme defines itself again and everything redraws."
	Current isNil ifFalse: [Current refresh].
	World restyleAll
!
reset
	Current isNil ifFalse: [Current reset]
! !

!Theme methodsFor: 'drawing'!
shade: aRectangle from: topColor to: bottomColor on: aCanvas
	"Fill aRectangle shading down from topColor to bottomColor, a row at a time."
	| h |
	h := aRectangle height ceiling.
	h <= 1 ifTrue: [^aCanvas fillRect: aRectangle color: topColor].
	0 to: h - 1 do: [:y |
		aCanvas fillRect: (aRectangle left @ (aRectangle top + y) extent: aRectangle width @ 1)
			color: (topColor mixed: y / (h - 1) with: bottomColor)]
!
drawBar: aRectangle on: aCanvas
	"A bar of controls (pane header, menu bar): the panel, or Haiku's menu-bar shading when bevelled."
	self isBevelled ifFalse: [^aCanvas fillRect: aRectangle color: self panel].
	self shade: aRectangle from: (self color: #buttonTop) to: (self color: #buttonBottom) on: aCanvas.
	aCanvas fillRect: (aRectangle origin extent: aRectangle width @ 1) color: (self color: #bevelLight)
!
drawRaised: aRectangle pressed: pressed hover: hover on: aCanvas
	"Haiku's button: a soft outline, a gray border, a light top edge over shading that darkens downwards; pressed, darker and lit from below."
	| r top bottom |
	r := aRectangle.
	aCanvas fillRect: r color: (self panel mixed: 0.5 with: (self color: #bevelDark)).
	aCanvas fillRect: (r left @ (r bottom - 1) extent: r width @ 1) color: (self panel mixed: 0.6 with: Color white).
	r := r insetBy: 1.
	aCanvas strokeRect: r color: (self color: #bevelDark) width: 1.
	r := r insetBy: 1.
	top := self color: #buttonTop.
	bottom := self color: #buttonBottom.
	pressed ifTrue: [top := self color: #pressed. bottom := (self color: #pressed) mixed: 0.6 with: top].
	(hover and: [pressed not]) ifTrue: [top := top mixed: 0.5 with: Color white. bottom := bottom mixed: 0.4 with: Color white].
	self shade: r from: top to: bottom on: aCanvas.
	pressed ifFalse: [
		aCanvas fillRect: (r origin extent: r width @ 1) color: (self color: #bevelLight).
		aCanvas fillRect: (r origin extent: 1 @ r height) color: (self color: #bevelLight).
		aCanvas fillRect: (r left @ (r bottom - 1) extent: r width @ 1) color: (bottom mixed: 0.25 with: (self color: #bevelDark))]
! !

!Theme class methodsFor: 'accessing'!
use: aTheme
	"Make aTheme current and redraw everything in it."
	Current := aTheme.
	aTheme applyFonts.
	aTheme publishPalette.
	World restyleAll
!
toggle
	"Switch between the Blue Book and the Haiku theme."
	self use: (self current isBevelled ifTrue: [self blueBook] ifFalse: [self haiku])
! !

!Theme class methodsFor: 'palette'!
chromeColorNames
	"The colors of the window chrome a theme may define, published for the window system (Window draws its tab with them)."
	^#(#tab #tabLight #tabEdge #tabInactive #tabInactiveLight #tabInactiveEdge)
! !
