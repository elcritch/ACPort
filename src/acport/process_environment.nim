import std/[os, strtabs]

proc newProcessEnvironment*(): StringTableRef =
  ## Create a table with the native platform's environment key semantics.
  when defined(windows): newStringTable(modeCaseInsensitive)
  else: newStringTable(modeCaseSensitive)

proc processEnvironment*(overrides: StringTableRef): StringTableRef =
  ## Copy the inherited environment before applying caller overrides.
  result = newProcessEnvironment()
  for key, value in envPairs():
    when defined(windows):
      if key.len == 0:
        # envPairs splits the leading '=' of Windows drive entries such as '=C:'.
        let separator = value.find('=')
        if separator > 0:
          result["=" & value[0 ..< separator]] = value[separator + 1 .. ^1]
        continue
    result[key] = value
  if overrides != nil:
    for key, value in overrides: result[key] = value
