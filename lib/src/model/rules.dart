import 'issue.dart';

/// Every rule perf_doctor knows, in one place.
///
/// Codes follow the family scheme: an area prefix plus a number.
/// MEM = memory, PERF = build-time and rebuild waste, BUILD = release settings.
abstract final class Rules {
  static const mem001 = Rule(
    code: 'MEM001',
    category: Category.memory,
    severity: Severity.high,
    titleEn: 'Controller is created but never disposed',
    titleAr: 'متحكّم يُنشأ ولا يُغلق أبداً',
    whyEn:
        'The object stays alive after the screen is gone, together with everything it holds. '
        'On a screen the user opens and closes, this is how a leak looks.',
    whyAr: 'الكائن بيفضل عايش بعد ما الشاشة تتقفل، ومعه كل حاجة ماسكها. '
        'على شاشة المستخدم بيدخلها ويطلع منها، ده بالظبط شكل التسريب.',
    fixEn:
        'Dispose it: add the call to the existing dispose(), or add a dispose() override.',
    fixAr:
        'يتقفل: إضافة الاستدعاء في dispose() الموجودة، أو إضافة dispose() لو مش موجودة.',
    autoFixable: true,
  );

  static const mem002 = Rule(
    code: 'MEM002',
    category: Category.memory,
    severity: Severity.medium,
    titleEn: 'Listener is added and never removed',
    titleAr: 'مستمع بيتضاف وعمره ما بيتشال',
    whyEn:
        'Every addListener keeps the callback alive. Without a matching removeListener the '
        'object and its closure outlive the screen.',
    whyAr:
        'كل addListener بيمسك الكولباك. من غير removeListener مقابله، الكائن والكلوزر '
        'بيفضلوا عايشين بعد الشاشة.',
    fixEn:
        'Add a removeListener for the same callback in dispose(). The fixer will not guess '
        'which callback was passed, so this one is yours.',
    fixAr:
        'ضيف removeListener لنفس الكولباك في dispose(). الأداة مش هتخمّن الكولباك اللي اتمرر، '
        'فالتعديل ده ليك.',
    autoFixable: false,
  );

  static const mem003 = Rule(
    code: 'MEM003',
    category: Category.memory,
    severity: Severity.medium,
    titleEn: 'Image is decoded at full resolution',
    titleAr: 'الصورة بتتفك بحجمها الكامل',
    whyEn:
        'A 2000 px photo drawn at 80 px still takes its full bitmap in memory: width x height x 4 '
        'bytes. cacheWidth/cacheHeight make the engine decode it at the size it is drawn.',
    whyAr:
        'صورة 2000 بكسل بتترسم في 80 بكسل بتاخد مكانها كامل في الذاكرة: العرض × الطول × 4 بايت. '
        'cacheWidth/cacheHeight بتخلي المحرك يفكها بالمقاس اللي بتترسم بيه.',
    fixEn:
        'Add cacheWidth/cacheHeight taken from the drawn width/height in the same call.',
    fixAr:
        'إضافة cacheWidth/cacheHeight من العرض والطول اللي في نفس الاستدعاء.',
    autoFixable: true,
  );

  static const mem004 = Rule(
    code: 'MEM004',
    category: Category.memory,
    severity: Severity.medium,
    titleEn: 'Cache grows without a bound',
    titleAr: 'كاش بيكبر من غير حد',
    whyEn:
        'A map or list that is written to but never trimmed keeps every entry until the app dies. '
        'Long sessions end in memory pressure, not in a crash you can trace.',
    whyAr:
        'الـmap أو الـlist اللي بيتكتب فيها وعمرها ما بتتشال بتحتفظ بكل حاجة لحد ما التطبيق يقفل. '
        'الجلسات الطويلة بتخلص بضغط على الذاكرة، مش بكراش تعرف تتبعه.',
    fixEn:
        'Give it a bound: an LRU with a maximum entry count, or remove entries when they are no '
        'longer needed. The right bound is a product decision, so this one is yours.',
    fixAr:
        'حدد له حد: LRU بعدد مدخلات أقصى، أو امسح المدخلات اللي مبقاش لها لازمة. '
        'الحد الصح قرار منتج، فالتعديل ده ليك.',
    autoFixable: false,
  );

  static const perf001 = Rule(
    code: 'PERF001',
    category: Category.performance,
    severity: Severity.high,
    titleEn: 'setState is called inside build',
    titleAr: 'setState بتتنادى جوه build',
    whyEn:
        'Calling setState during build schedules another build from inside the current one. '
        'Flutter throws "setState() or markNeedsBuild() called during build" or, worse, loops.',
    whyAr:
        'نداء setState أثناء build بيجدول build تاني من جوه الحالي. فلاتر بيرمي '
        '"setState() or markNeedsBuild() called during build" أو الأسوأ، بيلف في حلقة.',
    fixEn:
        'Move the state change to where the value is decided (an event handler, initState, or a '
        'post-frame callback). This rewrites logic, so the fixer will not touch it.',
    fixAr:
        'انقل تغيير الحالة للمكان اللي القيمة بتتقرر فيه (event handler أو initState أو '
        'post-frame callback). ده إعادة كتابة منطق، فالأداة مش هتلمسه.',
    autoFixable: false,
  );

  static const perf002 = Rule(
    code: 'PERF002',
    category: Category.performance,
    severity: Severity.high,
    titleEn: 'Heavy work runs inside build',
    titleAr: 'شغل تقيل بيتنفذ جوه build',
    whyEn:
        'build runs on every rebuild, often many times a second. Parsing, sorting, disk or network '
        'work there drops frames and blocks the main isolate.',
    whyAr:
        'build بيتنفذ مع كل rebuild، وممكن عشرات المرات في الثانية. التحليل أو الترتيب أو '
        'القراءة من الديسك أو الشبكة جوه build بيوقّع الفريمات ويقفل الـmain isolate.',
    fixEn:
        'Compute it once (initState, a memoised field, or a Future) and read the result in build. '
        'This moves logic, so the fixer will not touch it.',
    fixAr:
        'احسبها مرة واحدة (initState أو حقل محفوظ أو Future) واقرا الناتج في build. '
        'ده نقل منطق، فالأداة مش هتلمسه.',
    autoFixable: false,
  );

  static const perf003 = Rule(
    code: 'PERF003',
    category: Category.performance,
    severity: Severity.low,
    titleEn: 'Widget can be const',
    titleAr: 'الودجت ينفع تكون const',
    whyEn:
        'A const widget is created once and reused: the element is not rebuilt and the allocation '
        'is skipped. Without const, every rebuild allocates the same widget again.',
    whyAr:
        'الودجت الـconst بتتعمل مرة واحدة وبتتعاد: مش بتتبني تاني والحجز بيتخطى. '
        'من غير const، كل rebuild بيعمل نفس الودجت من جديد.',
    fixEn:
        'Add const to the constructor call (only when every argument is already a constant).',
    fixAr:
        'إضافة const على استدعاء الconstructor (بس لما كل الوسائط تكون ثابتة أصلاً).',
    autoFixable: true,
  );

  static const perf004 = Rule(
    code: 'PERF004',
    category: Category.performance,
    severity: Severity.medium,
    titleEn: 'MediaQuery.of() subscribes to every MediaQuery change',
    titleAr: 'MediaQuery.of() بتربط الودجت بكل تغييرات MediaQuery',
    whyEn:
        'MediaQuery.of(context) rebuilds the widget for every field: size, padding, viewInsets, '
        'brightness. The specific accessors (sizeOf, paddingOf, ...) only rebuild on that field.',
    whyAr:
        'MediaQuery.of(context) بتعيد بناء الودجت مع أي تغيير في أي حقل: المقاس، الحواف، '
        'لوحة المفاتيح، السطوع. الدوال المخصصة (sizeOf, paddingOf, ...) بتعيد البناء على الحقل ده بس.',
    fixEn:
        'Use the specific accessor when the code reads one field (MediaQuery.of(c).size -> MediaQuery.sizeOf(c)).',
    fixAr:
        'استخدم الدالة المخصصة لما الكود بيقرا حقل واحد (MediaQuery.of(c).size -> MediaQuery.sizeOf(c)).',
    autoFixable: true,
  );

  static const perf005 = Rule(
    code: 'PERF005',
    category: Category.performance,
    severity: Severity.medium,
    titleEn: 'Long list is built eagerly',
    titleAr: 'قائمة طويلة بتتبني كلها مرة واحدة',
    whyEn:
        'ListView(children: [...]) and a Column of many children build every child up front, '
        'including the ones off screen. A builder list builds only what is visible.',
    whyAr:
        'ListView(children: [...]) والـColumn بعدد أطفال كبير بيبنوا كل حاجة من الأول، '
        'حتى اللي بره الشاشة. القائمة الـbuilder بتبني اللي ظاهر بس.',
    fixEn:
        'Use ListView.builder / SliverList.builder. Restructuring, so the fixer will not do it.',
    fixAr:
        'استخدم ListView.builder أو SliverList.builder. ده تغيير هيكلي، فالأداة مش هتعمله.',
    autoFixable: false,
  );

  static const perf006 = Rule(
    code: 'PERF006',
    category: Category.performance,
    severity: Severity.low,
    titleEn: 'shrinkWrap forces the whole list to lay out',
    titleAr: 'shrinkWrap بيخلي القائمة كلها تتحسب',
    whyEn:
        'shrinkWrap: true makes the scrollable measure every child to size itself, which defeats '
        'lazy building and costs a full layout pass.',
    whyAr:
        'shrinkWrap: true بتخلي القائمة تقيس كل طفل عشان تعرف طولها، وده بيلغي البناء الكسول '
        'ويكلّف layout كامل.',
    fixEn:
        'Give the scrollable a bounded height (Expanded, SizedBox, Sliver) instead of shrinkWrap.',
    fixAr:
        'حدد للقائمة ارتفاع محدود (Expanded أو SizedBox أو Sliver) بدل shrinkWrap.',
    autoFixable: false,
  );

  static const perf007 = Rule(
    code: 'PERF007',
    category: Category.performance,
    severity: Severity.low,
    titleEn: 'Opacity widget forces a separate layer',
    titleAr: 'ودجت Opacity بتعمل طبقة منفصلة',
    whyEn:
        'Opacity wraps its child in a saveLayer, an offscreen buffer composited every frame. '
        'A colour with alpha, or AnimatedOpacity when it changes, costs nothing.',
    whyAr: 'Opacity بتحط الطفل في saveLayer، بافر منفصل بيتجمّع كل فريم. '
        'لون فيه شفافية، أو AnimatedOpacity لو القيمة بتتغير، مش بيكلّفوا حاجة.',
    fixEn:
        'Use a colour with alpha where the colour is known (Color.withValues), or '
        'AnimatedOpacity if it animates.',
    fixAr:
        'استخدم لون فيه شفافية لو اللون معروف (Color.withValues)، أو AnimatedOpacity لو القيمة بتتحرك.',
    autoFixable: false,
  );

  static const build001 = Rule(
    code: 'BUILD001',
    category: Category.build,
    severity: Severity.high,
    titleEn: 'Release build does not shrink or minify',
    titleAr: 'بناء الـrelease مش بيعمل تصغير ولا تشذيب',
    whyEn:
        'Without minifyEnabled and shrinkResources the release APK keeps unused code, unused '
        'resources and readable names. This is the cheapest size win there is.',
    whyAr:
        'من غير minifyEnabled و shrinkResources الـAPK بيحتفظ بكود وموارد مش مستخدمة وبأسماء '
        'مقروءة. ده أرخص مكسب في الحجم موجود.',
    fixEn:
        'Enable minifyEnabled and shrinkResources in the release buildType of app/build.gradle.',
    fixAr:
        'تشغيل minifyEnabled و shrinkResources في buildType اسمه release في app/build.gradle.',
    autoFixable: true,
  );

  static const build002 = Rule(
    code: 'BUILD002',
    category: Category.build,
    severity: Severity.medium,
    titleEn: 'Font family is declared but no code uses it',
    titleAr: 'خط معرّف في pubspec ومفيش كود بيستخدمه',
    whyEn:
        'A declared font family is bundled into every build, usually hundreds of kilobytes.',
    whyAr: 'الخط المعرّف بيتحزم في كل بناء، وعادةً مئات الكيلوبايتات.',
    fixEn:
        'Remove the family from the fonts section of pubspec.yaml (the files are moved to a backup).',
    fixAr:
        'شيل العائلة من قسم fonts في pubspec.yaml (الملفات بتتنقل لنسخة احتياطية).',
    autoFixable: true,
  );

  static const build003 = Rule(
    code: 'BUILD003',
    category: Category.build,
    severity: Severity.medium,
    titleEn: 'Asset is declared but no code references it',
    titleAr: 'أصل معرّف في pubspec ومفيش كود بيشاور عليه',
    whyEn:
        'A declared asset file ships in the bundle even when nothing loads it.',
    whyAr: 'الملف المعرّف بيتحزم مع التطبيق حتى لو مفيش حاجة بتحمّله.',
    fixEn:
        'Remove the entry from pubspec.yaml and move the file out of the tree (reversible).',
    fixAr: 'شيل السطر من pubspec.yaml وانقل الملف بره الشجرة (قابل للرجوع).',
    autoFixable: true,
  );

  static const build004 = Rule(
    code: 'BUILD004',
    category: Category.build,
    severity: Severity.low,
    titleEn: 'Asset directory holds files no code references',
    titleAr: 'مجلد أصول فيه ملفات مفيش كود بيشاور عليها',
    whyEn:
        'When a whole directory is declared, every file in it ships. Files nothing references are '
        'dead weight, but they can also be loaded by name at runtime, so this is a report only.',
    whyAr:
        'لما المجلد كله يتعرّف، كل ملف جواه بيتحزم. الملفات اللي مفيش حد بيشاور عليها وزن ميت، '
        'بس ممكن تتحمّل بالاسم وقت التشغيل، فده تقرير بس.',
    fixEn: 'Check each file, then delete it or declare only the files you use.',
    fixAr: 'راجع كل ملف، وبعدها امسحه أو عرّف الملفات اللي بتستخدمها بس.',
    autoFixable: false,
  );

  static const build005 = Rule(
    code: 'BUILD005',
    category: Category.size,
    severity: Severity.low,
    titleEn: 'Image asset is larger than it needs to be',
    titleAr: 'صورة أكبر من اللازم',
    whyEn:
        'An image stored at 4000 px is decoded at 4000 px even when drawn at 100. Storing a smaller '
        'file saves bundle size and memory at the same time.',
    whyAr:
        'صورة متخزنة بعرض 4000 بكسل بتتفك بـ4000 حتى لو بترسم في 100. تخزين ملف أصغر بيوفّر '
        'حجم الحزمة والذاكرة في نفس الوقت.',
    fixEn:
        'Downscale the file (opt-in: config --images). Lossy, so it never runs unless asked.',
    fixAr:
        'صغّر الملف (اختياري: config --images). فيه فقدان، فمش بيشتغل غير لما تطلبه.',
    autoFixable: false,
  );

  static const build006 = Rule(
    code: 'BUILD006',
    category: Category.build,
    severity: Severity.medium,
    titleEn: 'iOS release configuration does not strip symbols',
    titleAr: 'إعداد الـrelease على iOS مش بيشيل الرموز',
    whyEn: 'A Release configuration without DEPLOYMENT_POSTPROCESSING and '
        'STRIP_INSTALLED_PRODUCT ships symbol information the App Store does not need. '
        'The Xcode project file is a generated-looking structure the tool will not rewrite, '
        'so this one is reported with the exact settings instead of edited.',
    whyAr:
        'إعداد Release من غير DEPLOYMENT_POSTPROCESSING و STRIP_INSTALLED_PRODUCT بيحزم '
        'معلومات رموز مش محتاجها المتجر. ملف مشروع Xcode بنية مش المفروض الأداة تعيد كتابتها، '
        'فده بيتقرر بالإعدادات المطلوبة بدل ما يتعدل.',
    fixEn:
        'In Xcode, set DEPLOYMENT_POSTPROCESSING = YES and STRIP_INSTALLED_PRODUCT = YES '
        'for the Release configuration, or pass --obfuscate --split-debug-info to '
        'flutter build ipa.',
    fixAr:
        'في Xcode، خلي DEPLOYMENT_POSTPROCESSING = YES و STRIP_INSTALLED_PRODUCT = YES '
        'لإعداد Release، أو استخدم --obfuscate --split-debug-info مع flutter build ipa.',
    autoFixable: false,
  );

  static const perf008 = Rule(
    code: 'PERF008',
    category: Category.performance,
    severity: Severity.medium,
    titleEn: 'Synchronous file I/O on the UI isolate',
    titleAr: 'قراءة أو كتابة ملفات متزامنة على الـUI isolate',
    whyEn:
        'A synchronous file call blocks the isolate that draws frames. On a slow device or a '
        'large file that is a visible freeze, not a slow frame.',
    whyAr:
        'نداء الملفات المتزامن بيقفل الـisolate اللي بيرسم الفريمات. على جهاز بطيء أو ملف كبير '
        'ده تجميد واضح، مش فريم بطيء.',
    fixEn:
        'Use the async variant (readAsString, writeAsString) and await it off the frame.',
    fixAr:
        'استخدم النسخة الـasync (readAsString, writeAsString) واستناها بره الفريم.',
    autoFixable: false,
  );

  static const perf009 = Rule(
    code: 'PERF009',
    category: Category.performance,
    severity: Severity.medium,
    titleEn: 'Network call without a timeout',
    titleAr: 'نداء شبكة من غير مهلة',
    whyEn:
        'Without a timeout a request can hang for as long as the platform allows, and the screen '
        'that waits for it waits just as long.',
    whyAr:
        'من غير مهلة، الطلب ممكن يعلّق للمدة اللي النظام يسمح بها، والشاشة اللي مستنياه تستنى نفس المدة.',
    fixEn:
        'Add .timeout(...) to the call, and decide what the UI shows when it fires.',
    fixAr: 'ضيف .timeout(...) على النداء، وحدد الشاشة هتعرض إيه لما يحصل.',
    autoFixable: false,
  );

  static const perf010 = Rule(
    code: 'PERF010',
    category: Category.performance,
    severity: Severity.low,
    titleEn: 'Heavy work in initState',
    titleAr: 'شغل تقيل جوه initState',
    whyEn:
        'initState runs before the first frame of that screen. Parsing, file reads or network '
        'calls there delay the screen appearing.',
    whyAr:
        'initState بيتنفذ قبل أول فريم للشاشة. التحليل أو قراءة الملفات أو نداءات الشبكة جواه '
        'بيأخر ظهور الشاشة.',
    fixEn:
        'Start the work in a Future (or after the first frame) and show a loading state.',
    fixAr: 'ابدأ الشغل في Future (أو بعد أول فريم) واعرض حالة تحميل.',
    autoFixable: false,
  );

  static const native001 = Rule(
    code: 'NATIVE001',
    category: Category.performance,
    severity: Severity.medium,
    titleEn: 'Platform channel call from a hot path',
    titleAr: 'نداء platform channel من مسار متكرر',
    whyEn:
        'Every channel call crosses to the platform thread and back. Doing it in build or '
        'initState adds that round trip to a path that runs often.',
    whyAr:
        'كل نداء channel بيعدي للـplatform thread ويرجع. عمله في build أو initState بيضيف '
        'الرحلة دي لمسار بيتنفذ كتير.',
    fixEn:
        'Call it once and cache the answer, or move it out of build into an event.',
    fixAr: 'ناديه مرة واحدة وخزّن الناتج، أو انقله بره build لحدث.',
    autoFixable: false,
  );

  static const native002 = Rule(
    code: 'NATIVE002',
    category: Category.performance,
    severity: Severity.low,
    titleEn: 'Channel or plugin surface used in this app',
    titleAr: 'استخدام channel أو plugin في التطبيق',
    whyEn:
        'These are the places where work leaves Dart. The tool reports what the code shows and '
        'the plugin dependencies it can see; it does not claim to know what a plugin does inside.',
    whyAr:
        'دي الأماكن اللي الشغل بيخرج فيها بره Dart. الأداة بتقرر اللي الكود بيبينه والـplugins '
        'اللي شايفاها، ومش بتدّعي إنها تعرف جوه الـplugin بيعمل إيه.',
    fixEn:
        'Review each one: is it called at the right time, and does its work belong on the '
        'main isolate?',
    fixAr:
        'راجع كل واحد: هل بيتنادى في الوقت الصح، وشغله لازم يبقى على الـmain isolate؟',
    autoFixable: false,
  );

  static const disk001 = Rule(
    code: 'DISK001',
    category: Category.memory,
    severity: Severity.medium,
    titleEn: 'Cache manager configured without a size bound',
    titleAr: 'مدير كاش متظبط من غير حد للحجم',
    whyEn:
        'A cache with no maximum keeps everything it downloads. This is the usual reason an app '
        'that installs at 39 MB shows hundreds of megabytes of app data a few days later.',
    whyAr:
        'الكاش من غير حد أقصى بيحتفظ بكل حاجة نزّلها. ده السبب المعتاد إن تطبيق بيتركب بـ39 '
        'ميجا يبقى بيه مئات الميجابايت بيانات بعد كام يوم.',
    fixEn:
        'Set maxNrOfCacheObjects and maxStalePeriod on the Config, and clear stale entries.',
    fixAr:
        'حدد maxNrOfCacheObjects و maxStalePeriod في الـConfig، وامسح المدخلات القديمة.',
    autoFixable: false,
  );

  static const disk002 = Rule(
    code: 'DISK002',
    category: Category.memory,
    severity: Severity.medium,
    titleEn: 'File written to the documents directory that belongs in cache',
    titleAr: 'ملف بيتكتب في مجلد documents ومكانه الصح الكاش',
    whyEn:
        'Documents are backed up and never cleared by the system, so anything written there '
        'accumulates for the life of the install. Cache and temp directories can be reclaimed.',
    whyAr:
        'مجلد documents بيتعمله نسخ احتياطي والنظام عمره ما بيمسحه، فأي حاجة بتتكتب فيه بتتراكم '
        'طول عمر التثبيت. مجلدات الكاش والـtemp ينفع النظام يسترجعها.',
    fixEn:
        'Write derived files to the temporary or support directory; keep documents for what '
        'the user created.',
    fixAr:
        'اكتب الملفات المشتقة في مجلد temp أو support؛ سيب documents لحاجة المستخدم نفسه.',
    autoFixable: false,
  );

  static const List<Rule> all = [
    mem001,
    mem002,
    mem003,
    mem004,
    perf001,
    perf002,
    perf003,
    perf004,
    perf005,
    perf006,
    perf007,
    perf008,
    perf009,
    perf010,
    native001,
    native002,
    disk001,
    disk002,
    build001,
    build002,
    build003,
    build004,
    build005,
    build006,
  ];

  static Rule? byCode(String code) {
    final upper = code.toUpperCase();
    for (final r in all) {
      if (r.code == upper) return r;
    }
    return null;
  }
}
