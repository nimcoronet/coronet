import std/unittest
import nimbase/tools/inflector

suite "inflector":
  test "ucFirst":
    let scenarios = [
      ("", ""),
      (" ", " "),
      ("Test", "Test"),
      ("test", "Test"),
      ("test test2", "Test test2"),
      ("éclair", "Éclair"),
    ]
    for (val, expected) in scenarios:
      check ucFirst(val) == expected

  test "columnify":
    let scenarios = [
      ("", ""),
      ("   ", ""),
      ("123", "123"),
      ("Test.", "Test."),
      (" test ", "test"),
      ("test1.test2", "test1.test2"),
      ("@test!abc", "@testabc"),
      ("#test?abc", "#testabc"),
      ("123test(123)#", "123test123#"),
      ("test1--test2", "test1--test2"),
      ("a*b_c@d#e.f-g", "a*b_c@d#e.f-g"),
    ]
    for (val, expected) in scenarios:
      check columnify(val) == expected

  test "sentenize":
    let scenarios = [
      ("", ""),
      ("   ", ""),
      (".", "."),
      ("?", "?"),
      ("!", "!"),
      ("Test", "Test."),
      (" test ", "Test."),
      ("hello world", "Hello world."),
      ("hello world.", "Hello world."),
      ("hello world!", "Hello world!"),
      ("hello world?", "Hello world?"),
    ]
    for (val, expected) in scenarios:
      check sentenize(val) == expected

  test "sanitize":
    check sanitize("", "") == ""
    check sanitize(" ", "") == " "
    check sanitize(" ", " ") == ""
    check sanitize("", "[A-Z]") == ""
    check sanitize("abcABC", "[A-Z]") == "abc"
    expect ValueError:
      discard sanitize("abcABC", "[A-Z")

  test "snakecase":
    let scenarios = [
      ("", ""),
      ("  ", ""),
      ("!@#$%^", ""),
      ("...", ""),
      ("_", ""),
      ("John Doe", "john_doe"),
      ("John_Doe", "john_doe"),
      (".a!b@c#d$e%123. ", "a_b_c_d_e_123"),
      ("HelloWorld", "hello_world"),
      ("HelloWorld1HelloWorld2", "hello_world1_hello_world2"),
      ("TEST", "test"),
      ("testABR", "test_abr"),
      ("myTestDB", "my_test_db"),
    ]
    for (val, expected) in scenarios:
      check snakecase(val) == expected

  test "camelize":
    let scenarios = [
      ("", ""),
      (" ", ""),
      ("Test", "Test"),
      ("test", "Test"),
      ("testTest2", "TestTest2"),
      ("TestTest2", "TestTest2"),
      ("test test2", "TestTest2"),
      ("test-test2", "TestTest2"),
      ("test'test2", "TestTest2"),
      ("test1test2", "Test1test2"),
      ("1test-test2", "1testTest2"),
      ("123", "123"),
      ("123a", "123a"),
    ]
    for (val, expected) in scenarios:
      check camelize(val) == expected

  test "singularize":
    let scenarios = [
      ("abcnese", "abcnese"),
      ("deer", "deer"),
      ("sheep", "sheep"),
      ("measles", "measles"),
      ("pox", "pox"),
      ("media", "media"),
      ("bliss", "bliss"),
      ("sea-bass", "sea-bass"),
      ("Statuses", "Status"),
      ("Feet", "Foot"),
      ("Teeth", "Tooth"),
      ("abcmenus", "abcmenu"),
      ("Quizzes", "Quiz"),
      ("Matrices", "Matrix"),
      ("Vertices", "Vertex"),
      ("Indices", "Index"),
      ("Aliases", "Alias"),
      ("Alumni", "Alumnus"),
      ("Bacilli", "Bacillus"),
      ("Cacti", "Cactus"),
      ("Fungi", "Fungus"),
      ("Nuclei", "Nucleus"),
      ("Radii", "Radius"),
      ("Stimuli", "Stimulus"),
      ("Syllabi", "Syllabus"),
      ("Termini", "Terminus"),
      ("Viri", "Virus"),
      ("Faxes", "Fax"),
      ("Crises", "Crisis"),
      ("Axes", "Axis"),
      ("Shoes", "Shoe"),
      ("abcoes", "abco"),
      ("Houses", "House"),
      ("Mice", "Mouse"),
      ("abcxes", "abcx"),
      ("Movies", "Movie"),
      ("Series", "Series"),
      ("abcquies", "abcquy"),
      ("Relatives", "Relative"),
      ("Drives", "Drive"),
      ("aardwolves", "aardwolf"),
      ("Analyses", "Analysis"),
      ("Diagnoses", "Diagnosis"),
      ("People", "Person"),
      ("Men", "Man"),
      ("Children", "Child"),
      ("News", "News"),
      ("Netherlands", "Netherlands"),
      ("Tableaus", "Tableau"),
      ("Currencies", "Currency"),
      ("abcs", "abc"),
      ("abc", "abc"),
      ("", ""),
    ]
    for (word, expected) in scenarios:
      check singularize(word) == expected
