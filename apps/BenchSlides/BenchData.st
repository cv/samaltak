Object subclass: #BenchData
	instanceVariableNames: ''
	classVariableNames: ''
	package: 'BenchSlides'!

BenchData comment: 'I hold the results the slides show, taken from vm/tests/bench/results/arm64-matched-heap-2026-11-28 (and amd64-matched-heap-2026-11-28 for the comparison): fresh-process wall time ratios, Samaltak over Pharo, lower is faster. Medians of three processes, suites as geomeans.'!

!BenchData class methodsFor: 'suites'!
awfy
	"workload, opt / Pharo 14, baseline / Pharo 14, opt / Pharo 12, baseline / Pharo 12: whole-process wall time ratios"
	^#(#('Bounce' 0.2032 0.1302 0.2132 0.1366) #('CD' 0.2864 0.2050 0.2942 0.2106) #('DeltaBlue' 0.4004 0.1387 0.4122 0.1428) #('Havlak' 0.2300 0.3296 0.2341 0.3355) #('Json' 0.2852 0.1521 0.3003 0.1601) #('List' 0.2073 0.1285 0.2162 0.1340) #('Mandelbrot' 0.1610 0.3228 0.1645 0.3299) #('NBody' 0.1825 0.5064 0.1767 0.4902) #('Permute' 0.2253 0.1376 0.2291 0.1399) #('Queens' 0.2086 0.1258 0.2090 0.1260) #('Richards' 0.2618 0.1274 0.2617 0.1274) #('Sieve' 0.2059 0.1615 0.2114 0.1658) #('Storage' 0.2153 0.1625 0.2343 0.1768) #('Towers' 0.2173 0.1221 0.2218 0.1246))
!
micro
	"workload, opt / Pharo 14, baseline / Pharo 14, opt / Pharo 12, baseline / Pharo 12: whole-process wall time ratios"
	^#(#('MicroFib' 0.2004 0.0859 0.2273 0.0974) #('MicroLoop' 0.2079 0.1402 0.2155 0.1453) #('MicroFloats' 0.1856 0.1239 0.1941 0.1296) #('MicroSends' 0.2084 0.1316 0.2180 0.1377) #('MicroBlocks' 0.2054 0.1464 0.2148 0.1531) #('MicroDict' 0.1537 0.1025 0.1598 0.1065) #('MicroStrings' 0.1986 0.1338 0.2130 0.1434) #('MicroAlloc' 0.2256 0.1344 0.2250 0.1340) #('MicroFactorial' 0.2002 0.0847 0.2027 0.0858))
!
realworld
	"workload, opt / Pharo 14, baseline / Pharo 14, opt / Pharo 12, baseline / Pharo 12: whole-process wall time ratios"
	^#(#('BinaryTrees' 0.1749 0.2215 0.3576 0.4530) #('Fasta' 0.3634 0.4558 0.3722 0.4670) #('KNucleotide' 0.1849 0.2251 0.1749 0.2130) #('ReverseComplement' 0.3220 0.5316 0.3362 0.5549) #('SpectralNorm' 0.2009 0.4896 0.2136 0.5206) #('Pidigits' 0.1983 0.1321 0.2060 0.1373) #('Strings' 0.2577 0.2273 0.2974 0.2624) #('Dictionaries' 0.1665 0.1888 0.2203 0.2498) #('OrderedCollections' 0.1737 0.1734 0.2593 0.2588) #('Sorting' 0.4826 0.5047 0.4929 0.5155) #('Enumeration' 0.2634 0.3046 0.3020 0.3492) #('PrintParse' 0.3925 0.4968 0.4599 0.5821) #('Exceptions' 0.4973 0.4184 0.5170 0.4350) #('Megamorphic' 0.2123 0.1259 0.2192 0.1300) #('DeepRecursion' 0.2798 0.2307 0.3226 0.2660) #('Perform' 0.3092 0.2837 0.3240 0.2973))
!
adverse
	"workload, opt / Pharo 14, baseline / Pharo 14, opt / Pharo 12, baseline / Pharo 12: whole-process wall time ratios"
	^#(#('AdvPointDict' 0.2334 0.0845 0.2501 0.0906) #('AdvPackedKeys' 0.2597 0.0895 0.2755 0.0949) #('AdvFloatSet' 0.2586 0.0996 0.2750 0.1059) #('AdvArrayKeys' 0.2561 0.0907 0.2685 0.0951) #('AdvAlignedInts' 0.2598 0.0905 0.2763 0.0962) #('AdvHugePrint' 0.6856 0.5583 0.7191 0.5856) #('AdvBigPrint' 0.3611 0.1855 0.3980 0.2045) #('AdvPingPong' 0.2820 0.1267 0.2991 0.1343) #('AdvDeepPingPong' 0.2530 0.0934 0.2651 0.0979) #('AdvYield' 0.2595 0.1021 0.2727 0.1073) #('AdvForkJoin' 0.2470 0.0932 0.2607 0.0984) #('AdvFork' 0.2528 0.0941 0.2619 0.0974) #('AdvBecome' 1.9880 1.9003 2.0500 1.9596) #('AdvValueWithArguments' 0.2264 0.1555 0.2373 0.1629) #('AdvBlocks' 0.2612 0.1536 0.2771 0.1629) #('AdvPerform3' 0.2447 0.1390 0.2467 0.1402) #('AdvFractions' 0.2768 0.0963 0.2800 0.0974))
!
benchmarksGame
	"program, opt / Pharo 14, opt / Pharo 12"
	^#(#('binarytrees-1' 0.1406 0.3080) #('fannkuchredux-1' 0.2277 0.2595) #('fasta-1' 0.1468 0.1487) #('fasta-2' 0.3080 0.3322) #('knucleotide-1' 0.1418 0.1626) #('knucleotide-2' 0.1839 0.1607) #('mandelbrot-1' 0.1388 0.1413) #('mandelbrot-2' 0.1437 0.1432) #('nbody-1' 0.1419 0.1478) #('pidigits-1' 0.2018 0.2181) #('revcomp-1' 0.1131 0.1349) #('revcomp-2' 0.4682 0.4839) #('spectralnorm-1' 0.1512 0.1545))
!
suites
	"suite, opt / Pharo 14 and baseline / Pharo 14 on ARM64, then on AMD64 (geomeans; 0: not measured)"
	^#(#('AWFY' 0.2292 0.1761 0.3586 0.2789) #('Micro' 0.1975 0.1181 0.3145 0.1896) #('Real-world' 0.2626 0.2812 0.3677 0.4142) #('Adverse' 0.3110 0.1425 0.4728 0.2115) #('Extremem' 0.2122 0.2571 0.1747 0.2569) #('Benchmarks Game' 0.1774 0 0.4354 0))
! !

!BenchData class methodsFor: 'totals'!
allShared
	"The 56 workloads of AWFY, Micro, Real-world and Adverse: opt / Pharo 14, baseline / Pharo 14, opt / Pharo 12, baseline / Pharo 12; workloads won by opt; the same on AMD64."
	^#(0.255 0.177 0.273 0.190 55 0.385 0.270 0.395 0.277)
!
extremem
	"system, process wall s, post-warm-up s, peak RSS MiB"
	^#(#(#opt 19.74 11.94 428.8) #(#baseline 23.92 14.50 410.0) #(#pharo12 71.35 43.68 215.2) #(#pharo14 93.02 56.70 230.7))
!
compile
	"AWFY first laps summed (run against Pharo 14): system, lap ms, compile ms; compile µs per unit of the full corpus"
	^#(#(#pharo14 1709.1 3.3 3.48) #(#baseline 1065.6 3.4 3.57) #(#opt 402.9 110.1 32.77))
!
legacy
	"The legacy microbenchmark suite, one fresh process each: system, process wall ms, peak RSS MiB"
	^#(#(#none 750.2 107.5) #(#baseline 205.6 109.9) #(#opt 114.2 121.7) #(#pharo12 685.7 128.0) #(#pharo14 792.9 142.1))
! !
