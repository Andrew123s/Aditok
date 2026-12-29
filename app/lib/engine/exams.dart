import 'course.dart';

/// An exam that many people take in a language, and what it asks for. Aditok's practice follows
/// its parts, with questions of its own.
class ExamStyle {
  const ExamStyle(this.name, {this.writes = true, this.speaks = true, this.note = ''});

  final String name, note;

  /// Whether the exam has these parts. All have reading and listening.
  final bool writes, speaks;
}

const _own = ExamStyle(
  'General exam',
  note:
      'There is no exam that everyone takes in this language, so the parts follow the usual four.',
);

ExamStyle _above(String exam, String top) => ExamStyle(
  'General exam',
  note: 'The $exam ends at $top, so there is no usual exam for this level.',
);

/// The exam that fits a level. Where an exam has levels of its own, the pair is a rough one.
ExamStyle examFor(String language, String level) {
  final high = const {'C1', 'C2'}.contains(level), low = const {'Pre-A1', 'A1'}.contains(level);
  final n = const ['Pre-A1', 'A1', 'A2', 'B1', 'B2', 'C1', 'C2'].indexOf(level).clamp(1, 6);
  final cefr = low ? 'A1' : level;
  return switch (language) {
    'de' => ExamStyle('Goethe-Zertifikat $cefr'),
    'fr' => ExamStyle('${high ? 'DALF' : 'DELF'} $cefr'),
    'es' => ExamStyle('DELE $cefr'),
    'it' => ExamStyle('CILS $cefr'),
    'cs' => n > 5 ? _above('CCE', 'C1') : ExamStyle('Czech Language Certificate Exam (CCE) $cefr'),
    'en' => ExamStyle(
      n >= 3 ? 'IELTS Academic' : 'Cambridge English $cefr',
      note: 'The parts are much the same in TOEFL and the Cambridge exams.',
    ),
    'pt' => const ExamStyle(
      'Celpe-Bras',
      note: 'One exam for every level from intermediate up. The result says which one you reached.',
    ),
    'nl' => switch (n) {
      6 => _above('CNaVT', 'C1'),
      5 => const ExamStyle('CNaVT Educatief Professioneel'),
      4 => const ExamStyle('Staatsexamen Nt2, Programma II'),
      _ => const ExamStyle('Staatsexamen Nt2, Programma I'),
    },
    'ru' => ExamStyle('TORFL (TRKI) near $cefr'),
    'tr' => n > 5 ? _above('TYS', 'C1') : const ExamStyle('Türkçe Yeterlik Sınavı (TYS)'),
    'ja' when n > 5 => _above('JLPT', 'N1'),
    'ja' => ExamStyle(
      'JLPT N${(6 - n).clamp(1, 5)}',
      writes: false,
      speaks: false,
      note: 'The JLPT has no writing and no speaking part.',
    ),
    'ko' => ExamStyle(
      n < 3 ? 'TOPIK I' : 'TOPIK II',
      writes: n >= 3,
      speaks: false,
      note: n < 3
          ? 'TOPIK I has only reading and listening. Speaking is a separate test.'
          : 'Speaking is a separate test, TOPIK Speaking.',
    ),
    'zh' => ExamStyle(
      const ['HSK 1 and 2', 'HSK 3', 'HSK 4', 'HSK 5 and 6', 'HSK 7 to 9', 'HSK 7 to 9'][n - 1],
      writes: n >= 2,
      speaks: n >= 2,
      note: n >= 2 ? '' : 'The new HSK tests speaking from HSK 3 on.',
    ),
    _ => _own,
  };
}

/// How many questions each part takes from the course.
const examParts = [
  (key: 'language', title: 'Grammar and words', kinds: ['choose'], most: 12),
  (key: 'reading', title: 'Reading', kinds: ['read'], most: 10),
  (key: 'listening', title: 'Listening', kinds: ['listen', 'dictate'], most: 10),
];

/// Ways of speaking a language that Mara can use. The first one is how the course is written.
const _varieties = {
  'en': ['International', 'British', 'American', 'Australian', 'Irish', 'Indian'],
  'de': ['Germany', 'Austria', 'Switzerland'],
  'fr': ['France', 'Québec', 'Belgium', 'Switzerland', 'West Africa'],
  'es': ['Spain', 'Mexico', 'Colombia', 'Argentina', 'Chile', 'Peru'],
  'pt': ['Brazil', 'Portugal'],
  'nl': ['Netherlands', 'Flanders'],
  'it': ['Italy', 'Italian Switzerland'],
  'zh': ['Mainland China', 'Taiwan', 'Singapore'],
  'ar': ['Modern Standard', 'Egypt', 'Levant', 'Gulf', 'Morocco'],
  'ko': ['Seoul', 'Busan'],
  'ja': ['Tokyo', 'Kansai'],
  'sw': ['Tanzania', 'Kenya'],
};

List<String> varietiesOf(Course course) => _varieties[course.tongue.code] ?? const [];
