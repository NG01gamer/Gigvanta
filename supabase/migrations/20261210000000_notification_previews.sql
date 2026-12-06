-- Gigvanta: the text a "New message" or "New comment on your post"
-- notification shows is shortened between whole characters, with "…" when
-- something was cut, as the app does offline (fmt::elide).
--
-- The triggers cut the text with left(body, 120) / left(body, 80): a cut
-- inside an emoji sequence left part of it, which shows as a different emoji
-- (a family cut after "man + joiner + woman" became two separate people),
-- and nothing said the text went on. Earlier migrations are deployed and
-- left untouched; this replaces the two trigger functions.
--
-- private.elide(text, n) keeps the text as it is when it fits in n UTF-16
-- code units (the app's measure). Otherwise it keeps as many whole characters
-- as fit in n - 1 units and adds "…". A character here is a grapheme as
-- people see it, by the rules of Unicode's text segmentation (UAX #29,
-- extended grapheme clusters, Unicode 16.0, as Qt 6.8 that the app ships
-- with): a letter with its accents or vowel signs, an Indic conjunct joined
-- by a virama, a Hangul syllable, an emoji with its skin tone, variation
-- selector or joined parts, a flag, a keycap, CR LF.
--
-- Postgres has no grapheme breaking of its own, so the code points the rules
-- need to tell apart are listed in private.grapheme_breaks, made from
-- Unicode 16.0's GraphemeBreakProperty.txt, emoji-data.txt
-- (Extended_Pictographic) and DerivedCoreProperties.txt (InCB). Anything not
-- listed is an ordinary character. Kinds:
--   CR, LF, Control, Prepend, SpacingMark, ZWJ, RI (regional indicator),
--   L, V, T (Hangul jamo; the LV and LVT syllables are worked out from the
--   code point), EP (Extended_Pictographic);
--   Extend: Grapheme_Cluster_Break=Extend, split by InCB into Linker (a
--   virama that joins consonants), ExtendI (InCB=Extend) and plain Extend;
--   Consonant: InCB=Consonant.
--
-- This follows Unicode's own break tests (GraphemeBreakTest.txt) exactly.
-- Ordinary syllables (Bengali "কি", Tamil "கொ", Devanagari "क्ष", Thai "กำ",
-- kana with dakuten, ...) are cut as the app cuts them. Qt adds rules of its
-- own for some scripts, so the app still differs in a few places: Qt breaks
-- before some uncommon signs after an Indic or Tibetan consonant (such as
-- Devanagari U+0900, U+093A, U+094E) and before a vowel sign on an
-- independent vowel or on a letter of another script; and it applies its own
-- syllable rules to Myanmar (it splits "ကျ" and joins "ကာ", the opposite of
-- UAX #29), so a Burmese preview can end a character away from the app's.

drop function if exists private.grapheme_joined(text, int);
drop function if exists private.grapheme_extends(int);

create table if not exists private.grapheme_breaks (
  lo   int primary key,
  hi   int not null,
  kind text not null
);
revoke all on table private.grapheme_breaks from public, anon, authenticated;

delete from private.grapheme_breaks;
insert into private.grapheme_breaks (lo, hi, kind) values
  (0,9,'Control'), (10,10,'LF'), (11,12,'Control'), (13,13,'CR'), (14,31,'Control'),
  (127,159,'Control'), (169,169,'EP'), (173,173,'Control'), (174,174,'EP'), (768,879,'ExtendI'),
  (1155,1161,'ExtendI'), (1425,1469,'ExtendI'), (1471,1471,'ExtendI'), (1473,1474,'ExtendI'),
  (1476,1477,'ExtendI'), (1479,1479,'ExtendI'), (1536,1541,'Prepend'), (1552,1562,'ExtendI'),
  (1564,1564,'Control'), (1611,1631,'ExtendI'), (1648,1648,'ExtendI'), (1750,1756,'ExtendI'),
  (1757,1757,'Prepend'), (1759,1764,'ExtendI'), (1767,1768,'ExtendI'), (1770,1773,'ExtendI'),
  (1807,1807,'Prepend'), (1809,1809,'ExtendI'), (1840,1866,'ExtendI'), (1958,1968,'ExtendI'),
  (2027,2035,'ExtendI'), (2045,2045,'ExtendI'), (2070,2073,'ExtendI'), (2075,2083,'ExtendI'),
  (2085,2087,'ExtendI'), (2089,2093,'ExtendI'), (2137,2139,'ExtendI'), (2192,2193,'Prepend'),
  (2199,2207,'ExtendI'), (2250,2273,'ExtendI'), (2274,2274,'Prepend'), (2275,2306,'ExtendI'),
  (2307,2307,'SpacingMark'), (2325,2361,'Consonant'), (2362,2362,'ExtendI'),
  (2363,2363,'SpacingMark'), (2364,2364,'ExtendI'), (2366,2368,'SpacingMark'), (2369,2376,'ExtendI'),
  (2377,2380,'SpacingMark'), (2381,2381,'Linker'), (2382,2383,'SpacingMark'), (2385,2391,'ExtendI'),
  (2392,2399,'Consonant'), (2402,2403,'ExtendI'), (2424,2431,'Consonant'), (2433,2433,'ExtendI'),
  (2434,2435,'SpacingMark'), (2453,2472,'Consonant'), (2474,2480,'Consonant'),
  (2482,2482,'Consonant'), (2486,2489,'Consonant'), (2492,2492,'ExtendI'), (2494,2494,'ExtendI'),
  (2495,2496,'SpacingMark'), (2497,2500,'ExtendI'), (2503,2504,'SpacingMark'),
  (2507,2508,'SpacingMark'), (2509,2509,'Linker'), (2519,2519,'ExtendI'), (2524,2525,'Consonant'),
  (2527,2527,'Consonant'), (2530,2531,'ExtendI'), (2544,2545,'Consonant'), (2558,2558,'ExtendI'),
  (2561,2562,'ExtendI'), (2563,2563,'SpacingMark'), (2620,2620,'ExtendI'), (2622,2624,'SpacingMark'),
  (2625,2626,'ExtendI'), (2631,2632,'ExtendI'), (2635,2637,'ExtendI'), (2641,2641,'ExtendI'),
  (2672,2673,'ExtendI'), (2677,2677,'ExtendI'), (2689,2690,'ExtendI'), (2691,2691,'SpacingMark'),
  (2709,2728,'Consonant'), (2730,2736,'Consonant'), (2738,2739,'Consonant'), (2741,2745,'Consonant'),
  (2748,2748,'ExtendI'), (2750,2752,'SpacingMark'), (2753,2757,'ExtendI'), (2759,2760,'ExtendI'),
  (2761,2761,'SpacingMark'), (2763,2764,'SpacingMark'), (2765,2765,'Linker'), (2786,2787,'ExtendI'),
  (2809,2809,'Consonant'), (2810,2815,'ExtendI'), (2817,2817,'ExtendI'), (2818,2819,'SpacingMark'),
  (2837,2856,'Consonant'), (2858,2864,'Consonant'), (2866,2867,'Consonant'), (2869,2873,'Consonant'),
  (2876,2876,'ExtendI'), (2878,2879,'ExtendI'), (2880,2880,'SpacingMark'), (2881,2884,'ExtendI'),
  (2887,2888,'SpacingMark'), (2891,2892,'SpacingMark'), (2893,2893,'Linker'), (2901,2903,'ExtendI'),
  (2908,2909,'Consonant'), (2911,2911,'Consonant'), (2914,2915,'ExtendI'), (2929,2929,'Consonant'),
  (2946,2946,'ExtendI'), (3006,3006,'ExtendI'), (3007,3007,'SpacingMark'), (3008,3008,'ExtendI'),
  (3009,3010,'SpacingMark'), (3014,3016,'SpacingMark'), (3018,3020,'SpacingMark'),
  (3021,3021,'ExtendI'), (3031,3031,'ExtendI'), (3072,3072,'ExtendI'), (3073,3075,'SpacingMark'),
  (3076,3076,'ExtendI'), (3093,3112,'Consonant'), (3114,3129,'Consonant'), (3132,3132,'ExtendI'),
  (3134,3136,'ExtendI'), (3137,3140,'SpacingMark'), (3142,3144,'ExtendI'), (3146,3148,'ExtendI'),
  (3149,3149,'Linker'), (3157,3158,'ExtendI'), (3160,3162,'Consonant'), (3170,3171,'ExtendI'),
  (3201,3201,'ExtendI'), (3202,3203,'SpacingMark'), (3260,3260,'ExtendI'), (3262,3262,'SpacingMark'),
  (3263,3264,'ExtendI'), (3265,3265,'SpacingMark'), (3266,3266,'ExtendI'), (3267,3268,'SpacingMark'),
  (3270,3272,'ExtendI'), (3274,3277,'ExtendI'), (3285,3286,'ExtendI'), (3298,3299,'ExtendI'),
  (3315,3315,'SpacingMark'), (3328,3329,'ExtendI'), (3330,3331,'SpacingMark'),
  (3349,3386,'Consonant'), (3387,3388,'ExtendI'), (3390,3390,'ExtendI'), (3391,3392,'SpacingMark'),
  (3393,3396,'ExtendI'), (3398,3400,'SpacingMark'), (3402,3404,'SpacingMark'), (3405,3405,'Linker'),
  (3406,3406,'Prepend'), (3415,3415,'ExtendI'), (3426,3427,'ExtendI'), (3457,3457,'ExtendI'),
  (3458,3459,'SpacingMark'), (3530,3530,'ExtendI'), (3535,3535,'ExtendI'), (3536,3537,'SpacingMark'),
  (3538,3540,'ExtendI'), (3542,3542,'ExtendI'), (3544,3550,'SpacingMark'), (3551,3551,'ExtendI'),
  (3570,3571,'SpacingMark'), (3633,3633,'ExtendI'), (3635,3635,'SpacingMark'), (3636,3642,'ExtendI'),
  (3655,3662,'ExtendI'), (3761,3761,'ExtendI'), (3763,3763,'SpacingMark'), (3764,3772,'ExtendI'),
  (3784,3790,'ExtendI'), (3864,3865,'ExtendI'), (3893,3893,'ExtendI'), (3895,3895,'ExtendI'),
  (3897,3897,'ExtendI'), (3902,3903,'SpacingMark'), (3953,3966,'ExtendI'), (3967,3967,'SpacingMark'),
  (3968,3972,'ExtendI'), (3974,3975,'ExtendI'), (3981,3991,'ExtendI'), (3993,4028,'ExtendI'),
  (4038,4038,'ExtendI'), (4141,4144,'ExtendI'), (4145,4145,'SpacingMark'), (4146,4151,'ExtendI'),
  (4153,4154,'ExtendI'), (4155,4156,'SpacingMark'), (4157,4158,'ExtendI'), (4182,4183,'SpacingMark'),
  (4184,4185,'ExtendI'), (4190,4192,'ExtendI'), (4209,4212,'ExtendI'), (4226,4226,'ExtendI'),
  (4228,4228,'SpacingMark'), (4229,4230,'ExtendI'), (4237,4237,'ExtendI'), (4253,4253,'ExtendI'),
  (4352,4447,'L'), (4448,4519,'V'), (4520,4607,'T'), (4957,4959,'ExtendI'), (5906,5909,'ExtendI'),
  (5938,5940,'ExtendI'), (5970,5971,'ExtendI'), (6002,6003,'ExtendI'), (6068,6069,'ExtendI'),
  (6070,6070,'SpacingMark'), (6071,6077,'ExtendI'), (6078,6085,'SpacingMark'), (6086,6086,'ExtendI'),
  (6087,6088,'SpacingMark'), (6089,6099,'ExtendI'), (6109,6109,'ExtendI'), (6155,6157,'ExtendI'),
  (6158,6158,'Control'), (6159,6159,'ExtendI'), (6277,6278,'ExtendI'), (6313,6313,'ExtendI'),
  (6432,6434,'ExtendI'), (6435,6438,'SpacingMark'), (6439,6440,'ExtendI'), (6441,6443,'SpacingMark'),
  (6448,6449,'SpacingMark'), (6450,6450,'ExtendI'), (6451,6456,'SpacingMark'), (6457,6459,'ExtendI'),
  (6679,6680,'ExtendI'), (6681,6682,'SpacingMark'), (6683,6683,'ExtendI'), (6741,6741,'SpacingMark'),
  (6742,6742,'ExtendI'), (6743,6743,'SpacingMark'), (6744,6750,'ExtendI'), (6752,6752,'ExtendI'),
  (6754,6754,'ExtendI'), (6757,6764,'ExtendI'), (6765,6770,'SpacingMark'), (6771,6780,'ExtendI'),
  (6783,6783,'ExtendI'), (6832,6862,'ExtendI'), (6912,6915,'ExtendI'), (6916,6916,'SpacingMark'),
  (6964,6973,'ExtendI'), (6974,6977,'SpacingMark'), (6978,6980,'ExtendI'), (7019,7027,'ExtendI'),
  (7040,7041,'ExtendI'), (7042,7042,'SpacingMark'), (7073,7073,'SpacingMark'), (7074,7077,'ExtendI'),
  (7078,7079,'SpacingMark'), (7080,7085,'ExtendI'), (7142,7142,'ExtendI'), (7143,7143,'SpacingMark'),
  (7144,7145,'ExtendI'), (7146,7148,'SpacingMark'), (7149,7149,'ExtendI'), (7150,7150,'SpacingMark'),
  (7151,7155,'ExtendI'), (7204,7211,'SpacingMark'), (7212,7219,'ExtendI'), (7220,7221,'SpacingMark'),
  (7222,7223,'ExtendI'), (7376,7378,'ExtendI'), (7380,7392,'ExtendI'), (7393,7393,'SpacingMark'),
  (7394,7400,'ExtendI'), (7405,7405,'ExtendI'), (7412,7412,'ExtendI'), (7415,7415,'SpacingMark'),
  (7416,7417,'ExtendI'), (7616,7679,'ExtendI'), (8203,8203,'Control'), (8204,8204,'Extend'),
  (8205,8205,'ZWJ'), (8206,8207,'Control'), (8232,8238,'Control'), (8252,8252,'EP'),
  (8265,8265,'EP'), (8288,8303,'Control'), (8400,8432,'ExtendI'), (8482,8482,'EP'), (8505,8505,'EP'),
  (8596,8601,'EP'), (8617,8618,'EP'), (8986,8987,'EP'), (9000,9000,'EP'), (9096,9096,'EP'),
  (9167,9167,'EP'), (9193,9203,'EP'), (9208,9210,'EP'), (9410,9410,'EP'), (9642,9643,'EP'),
  (9654,9654,'EP'), (9664,9664,'EP'), (9723,9726,'EP'), (9728,9733,'EP'), (9735,9746,'EP'),
  (9748,9861,'EP'), (9872,9989,'EP'), (9992,10002,'EP'), (10004,10004,'EP'), (10006,10006,'EP'),
  (10013,10013,'EP'), (10017,10017,'EP'), (10024,10024,'EP'), (10035,10036,'EP'), (10052,10052,'EP'),
  (10055,10055,'EP'), (10060,10060,'EP'), (10062,10062,'EP'), (10067,10069,'EP'), (10071,10071,'EP'),
  (10083,10087,'EP'), (10133,10135,'EP'), (10145,10145,'EP'), (10160,10160,'EP'), (10175,10175,'EP'),
  (10548,10549,'EP'), (11013,11015,'EP'), (11035,11036,'EP'), (11088,11088,'EP'), (11093,11093,'EP'),
  (11503,11505,'ExtendI'), (11647,11647,'ExtendI'), (11744,11775,'ExtendI'), (12330,12335,'ExtendI'),
  (12336,12336,'EP'), (12349,12349,'EP'), (12441,12442,'ExtendI'), (12951,12951,'EP'),
  (12953,12953,'EP'), (42607,42610,'ExtendI'), (42612,42621,'ExtendI'), (42654,42655,'ExtendI'),
  (42736,42737,'ExtendI'), (43010,43010,'ExtendI'), (43014,43014,'ExtendI'), (43019,43019,'ExtendI'),
  (43043,43044,'SpacingMark'), (43045,43046,'ExtendI'), (43047,43047,'SpacingMark'),
  (43052,43052,'ExtendI'), (43136,43137,'SpacingMark'), (43188,43203,'SpacingMark'),
  (43204,43205,'ExtendI'), (43232,43249,'ExtendI'), (43263,43263,'ExtendI'), (43302,43309,'ExtendI'),
  (43335,43345,'ExtendI'), (43346,43346,'SpacingMark'), (43347,43347,'ExtendI'), (43360,43388,'L'),
  (43392,43394,'ExtendI'), (43395,43395,'SpacingMark'), (43443,43443,'ExtendI'),
  (43444,43445,'SpacingMark'), (43446,43449,'ExtendI'), (43450,43451,'SpacingMark'),
  (43452,43453,'ExtendI'), (43454,43455,'SpacingMark'), (43456,43456,'ExtendI'),
  (43493,43493,'ExtendI'), (43561,43566,'ExtendI'), (43567,43568,'SpacingMark'),
  (43569,43570,'ExtendI'), (43571,43572,'SpacingMark'), (43573,43574,'ExtendI'),
  (43587,43587,'ExtendI'), (43596,43596,'ExtendI'), (43597,43597,'SpacingMark'),
  (43644,43644,'ExtendI'), (43696,43696,'ExtendI'), (43698,43700,'ExtendI'), (43703,43704,'ExtendI'),
  (43710,43711,'ExtendI'), (43713,43713,'ExtendI'), (43755,43755,'SpacingMark'),
  (43756,43757,'ExtendI'), (43758,43759,'SpacingMark'), (43765,43765,'SpacingMark'),
  (43766,43766,'ExtendI'), (44003,44004,'SpacingMark'), (44005,44005,'ExtendI'),
  (44006,44007,'SpacingMark'), (44008,44008,'ExtendI'), (44009,44010,'SpacingMark'),
  (44012,44012,'SpacingMark'), (44013,44013,'ExtendI'), (55216,55238,'V'), (55243,55291,'T'),
  (64286,64286,'ExtendI'), (65024,65039,'ExtendI'), (65056,65071,'ExtendI'), (65279,65279,'Control'),
  (65438,65439,'ExtendI'), (65520,65531,'Control'), (66045,66045,'ExtendI'), (66272,66272,'ExtendI'),
  (66422,66426,'ExtendI'), (68097,68099,'ExtendI'), (68101,68102,'ExtendI'), (68108,68111,'ExtendI'),
  (68152,68154,'ExtendI'), (68159,68159,'ExtendI'), (68325,68326,'ExtendI'), (68900,68903,'ExtendI'),
  (68969,68973,'ExtendI'), (69291,69292,'ExtendI'), (69372,69375,'ExtendI'), (69446,69456,'ExtendI'),
  (69506,69509,'ExtendI'), (69632,69632,'SpacingMark'), (69633,69633,'ExtendI'),
  (69634,69634,'SpacingMark'), (69688,69702,'ExtendI'), (69744,69744,'ExtendI'),
  (69747,69748,'ExtendI'), (69759,69761,'ExtendI'), (69762,69762,'SpacingMark'),
  (69808,69810,'SpacingMark'), (69811,69814,'ExtendI'), (69815,69816,'SpacingMark'),
  (69817,69818,'ExtendI'), (69821,69821,'Prepend'), (69826,69826,'ExtendI'), (69837,69837,'Prepend'),
  (69888,69890,'ExtendI'), (69927,69931,'ExtendI'), (69932,69932,'SpacingMark'),
  (69933,69940,'ExtendI'), (69957,69958,'SpacingMark'), (70003,70003,'ExtendI'),
  (70016,70017,'ExtendI'), (70018,70018,'SpacingMark'), (70067,70069,'SpacingMark'),
  (70070,70078,'ExtendI'), (70079,70079,'SpacingMark'), (70080,70080,'ExtendI'),
  (70082,70083,'Prepend'), (70089,70092,'ExtendI'), (70094,70094,'SpacingMark'),
  (70095,70095,'ExtendI'), (70188,70190,'SpacingMark'), (70191,70193,'ExtendI'),
  (70194,70195,'SpacingMark'), (70196,70199,'ExtendI'), (70206,70206,'ExtendI'),
  (70209,70209,'ExtendI'), (70367,70367,'ExtendI'), (70368,70370,'SpacingMark'),
  (70371,70378,'ExtendI'), (70400,70401,'ExtendI'), (70402,70403,'SpacingMark'),
  (70459,70460,'ExtendI'), (70462,70462,'ExtendI'), (70463,70463,'SpacingMark'),
  (70464,70464,'ExtendI'), (70465,70468,'SpacingMark'), (70471,70472,'SpacingMark'),
  (70475,70476,'SpacingMark'), (70477,70477,'ExtendI'), (70487,70487,'ExtendI'),
  (70498,70499,'SpacingMark'), (70502,70508,'ExtendI'), (70512,70516,'ExtendI'),
  (70584,70584,'ExtendI'), (70585,70586,'SpacingMark'), (70587,70592,'ExtendI'),
  (70594,70594,'ExtendI'), (70597,70597,'ExtendI'), (70599,70601,'ExtendI'),
  (70602,70602,'SpacingMark'), (70604,70605,'SpacingMark'), (70606,70608,'ExtendI'),
  (70609,70609,'Prepend'), (70610,70610,'ExtendI'), (70625,70626,'ExtendI'),
  (70709,70711,'SpacingMark'), (70712,70719,'ExtendI'), (70720,70721,'SpacingMark'),
  (70722,70724,'ExtendI'), (70725,70725,'SpacingMark'), (70726,70726,'ExtendI'),
  (70750,70750,'ExtendI'), (70832,70832,'ExtendI'), (70833,70834,'SpacingMark'),
  (70835,70840,'ExtendI'), (70841,70841,'SpacingMark'), (70842,70842,'ExtendI'),
  (70843,70844,'SpacingMark'), (70845,70845,'ExtendI'), (70846,70846,'SpacingMark'),
  (70847,70848,'ExtendI'), (70849,70849,'SpacingMark'), (70850,70851,'ExtendI'),
  (71087,71087,'ExtendI'), (71088,71089,'SpacingMark'), (71090,71093,'ExtendI'),
  (71096,71099,'SpacingMark'), (71100,71101,'ExtendI'), (71102,71102,'SpacingMark'),
  (71103,71104,'ExtendI'), (71132,71133,'ExtendI'), (71216,71218,'SpacingMark'),
  (71219,71226,'ExtendI'), (71227,71228,'SpacingMark'), (71229,71229,'ExtendI'),
  (71230,71230,'SpacingMark'), (71231,71232,'ExtendI'), (71339,71339,'ExtendI'),
  (71340,71340,'SpacingMark'), (71341,71341,'ExtendI'), (71342,71343,'SpacingMark'),
  (71344,71351,'ExtendI'), (71453,71453,'ExtendI'), (71454,71454,'SpacingMark'),
  (71455,71455,'ExtendI'), (71458,71461,'ExtendI'), (71462,71462,'SpacingMark'),
  (71463,71467,'ExtendI'), (71724,71726,'SpacingMark'), (71727,71735,'ExtendI'),
  (71736,71736,'SpacingMark'), (71737,71738,'ExtendI'), (71984,71984,'ExtendI'),
  (71985,71989,'SpacingMark'), (71991,71992,'SpacingMark'), (71995,71998,'ExtendI'),
  (71999,71999,'Prepend'), (72000,72000,'SpacingMark'), (72001,72001,'Prepend'),
  (72002,72002,'SpacingMark'), (72003,72003,'ExtendI'), (72145,72147,'SpacingMark'),
  (72148,72151,'ExtendI'), (72154,72155,'ExtendI'), (72156,72159,'SpacingMark'),
  (72160,72160,'ExtendI'), (72164,72164,'SpacingMark'), (72193,72202,'ExtendI'),
  (72243,72248,'ExtendI'), (72249,72249,'SpacingMark'), (72250,72250,'Prepend'),
  (72251,72254,'ExtendI'), (72263,72263,'ExtendI'), (72273,72278,'ExtendI'),
  (72279,72280,'SpacingMark'), (72281,72283,'ExtendI'), (72324,72329,'Prepend'),
  (72330,72342,'ExtendI'), (72343,72343,'SpacingMark'), (72344,72345,'ExtendI'),
  (72751,72751,'SpacingMark'), (72752,72758,'ExtendI'), (72760,72765,'ExtendI'),
  (72766,72766,'SpacingMark'), (72767,72767,'ExtendI'), (72850,72871,'ExtendI'),
  (72873,72873,'SpacingMark'), (72874,72880,'ExtendI'), (72881,72881,'SpacingMark'),
  (72882,72883,'ExtendI'), (72884,72884,'SpacingMark'), (72885,72886,'ExtendI'),
  (73009,73014,'ExtendI'), (73018,73018,'ExtendI'), (73020,73021,'ExtendI'), (73023,73029,'ExtendI'),
  (73030,73030,'Prepend'), (73031,73031,'ExtendI'), (73098,73102,'SpacingMark'),
  (73104,73105,'ExtendI'), (73107,73108,'SpacingMark'), (73109,73109,'ExtendI'),
  (73110,73110,'SpacingMark'), (73111,73111,'ExtendI'), (73459,73460,'ExtendI'),
  (73461,73462,'SpacingMark'), (73472,73473,'ExtendI'), (73474,73474,'Prepend'),
  (73475,73475,'SpacingMark'), (73524,73525,'SpacingMark'), (73526,73530,'ExtendI'),
  (73534,73535,'SpacingMark'), (73536,73538,'ExtendI'), (73562,73562,'ExtendI'),
  (78896,78911,'Control'), (78912,78912,'ExtendI'), (78919,78933,'ExtendI'), (90398,90409,'ExtendI'),
  (90410,90412,'SpacingMark'), (90413,90415,'ExtendI'), (92912,92916,'ExtendI'),
  (92976,92982,'ExtendI'), (93539,93539,'V'), (93543,93546,'V'), (94031,94031,'ExtendI'),
  (94033,94087,'SpacingMark'), (94095,94098,'ExtendI'), (94180,94180,'ExtendI'),
  (94192,94193,'ExtendI'), (113821,113822,'ExtendI'), (113824,113827,'Control'),
  (118528,118573,'ExtendI'), (118576,118598,'ExtendI'), (119141,119145,'ExtendI'),
  (119149,119154,'ExtendI'), (119155,119162,'Control'), (119163,119170,'ExtendI'),
  (119173,119179,'ExtendI'), (119210,119213,'ExtendI'), (119362,119364,'ExtendI'),
  (121344,121398,'ExtendI'), (121403,121452,'ExtendI'), (121461,121461,'ExtendI'),
  (121476,121476,'ExtendI'), (121499,121503,'ExtendI'), (121505,121519,'ExtendI'),
  (122880,122886,'ExtendI'), (122888,122904,'ExtendI'), (122907,122913,'ExtendI'),
  (122915,122916,'ExtendI'), (122918,122922,'ExtendI'), (123023,123023,'ExtendI'),
  (123184,123190,'ExtendI'), (123566,123566,'ExtendI'), (123628,123631,'ExtendI'),
  (124140,124143,'ExtendI'), (124398,124399,'ExtendI'), (125136,125142,'ExtendI'),
  (125252,125258,'ExtendI'), (126976,127231,'EP'), (127245,127247,'EP'), (127279,127279,'EP'),
  (127340,127345,'EP'), (127358,127359,'EP'), (127374,127374,'EP'), (127377,127386,'EP'),
  (127405,127461,'EP'), (127462,127487,'RI'), (127489,127503,'EP'), (127514,127514,'EP'),
  (127535,127535,'EP'), (127538,127546,'EP'), (127548,127551,'EP'), (127561,127994,'EP'),
  (127995,127999,'ExtendI'), (128000,128317,'EP'), (128326,128591,'EP'), (128640,128767,'EP'),
  (128884,128895,'EP'), (128981,129023,'EP'), (129036,129039,'EP'), (129096,129103,'EP'),
  (129114,129119,'EP'), (129160,129167,'EP'), (129198,129279,'EP'), (129292,129338,'EP'),
  (129340,129349,'EP'), (129351,129791,'EP'), (130048,131069,'EP'), (917504,917535,'Control'),
  (917536,917631,'ExtendI'), (917632,917759,'Control'), (917760,917999,'ExtendI'),
  (918000,921599,'Control');

-- The kind of one code point: one of the above, or Other.
create or replace function private.grapheme_kind(p_cp int)
returns text
language sql stable parallel safe
set search_path = pg_catalog, pg_temp
as $$
  select case
    when p_cp between 44032 and 55203                   -- Hangul syllables
      then case when (p_cp - 44032) % 28 = 0 then 'LV' else 'LVT' end
    else coalesce((select g.kind
                     from (select lo, hi, kind from private.grapheme_breaks
                            where lo <= p_cp order by lo desc limit 1) g
                    where g.hi >= p_cp), 'Other')
  end;
$$;

create or replace function private.elide(p_text text, p_max int)
returns text
language plpgsql stable parallel safe
set search_path = pg_catalog, pg_temp
as $$
declare
  n     int := length(p_text);
  i     int := 0;
  units int := 0;
  lim   int;
  k     int := 0;      -- the longest prefix of whole characters that fits so far
  a     text;          -- the kinds of the code points before and after a position
  b     text;
  conj  int := 0;      -- 1 after an Indic consonant (and its marks), 2 once a virama followed (GB9c)
  pict  int := 0;      -- 1 after a pictograph (and Extend), 2 once a ZWJ followed (GB11)
  ri    int := 0;      -- regional indicators in a row (GB12, GB13)
begin
  if p_text is null or p_max is null then return p_text; end if;
  -- Fits (in UTF-16 units)?
  while i < n loop
    i := i + 1;
    units := units + case when ascii(substr(p_text, i, 1)) > 65535 then 2 else 1 end;
    exit when units > p_max;
  end loop;
  if units <= p_max then return p_text; end if;

  -- Room for the "…". Walk the characters from the start; i code points
  -- (units UTF-16 units) are passed, b is the kind of the i-th.
  lim := greatest(0, p_max - 1);
  i := 1;
  units := case when ascii(substr(p_text, 1, 1)) > 65535 then 2 else 1 end;
  b := private.grapheme_kind(ascii(substr(p_text, 1, 1)));
  while units <= lim loop
    a := b;
    conj := case when a = 'Consonant' then 1
                 when conj > 0 and a in ('ExtendI', 'ZWJ') then conj
                 when conj > 0 and a = 'Linker' then 2
                 else 0 end;
    pict := case when a = 'EP' then 1
                 when pict = 1 and a in ('Extend', 'ExtendI', 'Linker') then 1
                 when pict = 1 and a = 'ZWJ' then 2
                 else 0 end;
    ri := case when a = 'RI' then ri + 1 else 0 end;
    b := private.grapheme_kind(ascii(substr(p_text, i + 1, 1)));
    if not ((a = 'CR' and b = 'LF')                                                -- GB3
            or (a not in ('Control', 'CR', 'LF') and b not in ('Control', 'CR', 'LF')  -- GB4, GB5
                and ((a = 'L' and b in ('L', 'V', 'LV', 'LVT'))                    -- GB6
                     or (a in ('LV', 'V') and b in ('V', 'T'))                     -- GB7
                     or (a in ('LVT', 'T') and b = 'T')                            -- GB8
                     or b in ('Extend', 'ExtendI', 'Linker', 'ZWJ')                -- GB9
                     or b = 'SpacingMark'                                          -- GB9a
                     or a = 'Prepend'                                              -- GB9b
                     or (b = 'Consonant' and conj = 2)                             -- GB9c
                     or (a = 'ZWJ' and b = 'EP' and pict = 2)                      -- GB11
                     or (a = 'RI' and b = 'RI' and ri % 2 = 1)))) then             -- GB12, GB13
      k := i;                                                                      -- GB999
    end if;
    i := i + 1;
    units := units + case when ascii(substr(p_text, i, 1)) > 65535 then 2 else 1 end;
  end loop;
  return left(p_text, k) || '…';
end;
$$;

revoke all on function private.grapheme_kind(int) from public, anon, authenticated;
revoke all on function private.elide(text, int) from public, anon, authenticated;

-- New message: bump conversations.last_message_at and notify the other side
-- (as in 20261202000000_microwork.sql; the preview is now cut as above, from
-- the trimmed text, as MessagingService::sendMessage does).
create or replace function private.messages_after_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_conv   public.conversations%rowtype;
  v_other  uuid;
  v_sender text;
begin
  update public.conversations
     set last_message_at = greatest(coalesce(last_message_at, new.created_at), new.created_at)
   where id = new.conversation_id
  returning * into v_conv;
  v_other := case when v_conv.user_a = new.sender_id then v_conv.user_b else v_conv.user_a end;
  select display_name into v_sender from public.profiles where id = new.sender_id;
  perform private.notify(v_other, 'message', format('New message from %s', v_sender),
                         private.elide(regexp_replace(new.body, '^\s+|\s+$', '', 'g'), 120),
                         new.conversation_id);
  return null;
end;
$$;

-- A comment tells the post's author (as in
-- 20261205000000_comment_notifications.sql; the comment's text is now cut as
-- above, as PostsService::addComment does).
create or replace function private.post_comments_after_insert()
returns trigger
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare
  v_author    uuid;
  v_commenter text;
begin
  select author_id into v_author from public.posts where id = new.post_id and not deleted;
  if v_author is null or v_author = new.author_id or new.deleted
     or public.is_blocked(v_author, new.author_id) then
    return null;
  end if;
  select display_name into v_commenter from public.profiles where id = new.author_id;
  perform private.notify(v_author, 'comment', 'New comment on your post',
                         format('%s: %s', v_commenter, private.elide(new.body, 80)), new.post_id);
  return null;
end;
$$;

revoke all on function private.messages_after_insert() from public, anon, authenticated;
revoke all on function private.post_comments_after_insert() from public, anon, authenticated;

notify pgrst, 'reload schema';
