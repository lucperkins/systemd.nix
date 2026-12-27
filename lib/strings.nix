# The few string helpers nixpkgs' lib doesn't have: systemd's quoting rules,
# an integer parse that doesn't throw, and spelling suggestions.
{ lib }:
let
  inherit (builtins)
    elem
    elemAt
    filter
    foldl'
    isList
    isString
    match
    split
    stringLength
    ;
  inherit (lib) hasPrefix toLower;
in
rec {
  matches = re: s: match re s != null;

  splitOn = re: s: filter isString (split re s);
  words = s: filter (w: w != "") (splitOn "[ \t\n]+" s);

  # A value as the one line systemd makes of it: a trailing backslash joins a
  # line to the next one, leaving a space, and comments in between are
  # skipped. Newlines at the very end are dropped, since indented Nix strings
  # have one. Returns { value, error }; `value` never contains a line break, so
  # nothing written from it can smuggle in a directive.
  logicalLine =
    s:
    let
      physical = lib.splitString "\n" (lib.replaceStrings [ "\r\n" ] [ "\n" ] s);
      # An odd number of trailing backslashes: the last one isn't escaped.
      continues = l: lib.mod (stringLength (elemAt (match "(.*[^\\])?(\\\\*)" l) 1)) 2 == 1;
      append =
        st: l:
        st
        // {
          open = continues l;
          value = st.value + (if continues l then lib.removeSuffix "\\" l + " " else l);
        };
      step =
        st: raw:
        let
          l = elemAt (match "[ \t]*(.*)" raw) 0;
        in
        if st.error != null then
          st
        else if st.open then
          (if hasPrefix "#" l || hasPrefix ";" l then st else append st l)
        else if l == "" then
          st
        else
          st // { error = "contains a newline, which would end the directive"; };
      joined = foldl' step (append {
        value = "";
        error = null;
      } (lib.head physical)) (lib.tail physical);
      result =
        if lib.hasInfix "\n" s || lib.hasInfix "\r" s then
          joined
        else
          {
            value = s;
            error = null;
            open = lib.hasSuffix "\\" s && continues s;
          };
    in
    {
      inherit (result) value;
      error =
        if result.error != null then
          result.error
        else if lib.hasInfix "\r" result.value then
          "contains a carriage return, which would end the directive"
        else if result.open then
          "ends in a backslash, which would swallow the next line"
        else
          null;
    };

  # Decimal or 0x-prefixed string to integer; null if it isn't one or can't fit.
  toInt =
    s:
    let
      m = match "[+]?0*([0-9]+)" s;
      hex = match "[+]?0x0*([0-9a-fA-F]+)" s;
    in
    if
      m != null
      && (
        stringLength (elemAt m 0) <= 18
        || stringLength (elemAt m 0) == 19 && elemAt m 0 <= toString u64.maxInt
      )
    then
      builtins.fromJSON (elemAt m 0)
    else if hex != null && stringLength (elemAt hex 0) <= 15 then
      lib.fromHexString (elemAt hex 0)
    else
      null;

  # Unsigned 64-bit arithmetic. Nix only has signed integers, and fails when
  # they overflow, so a number is { half, odd }, for 2 * half + odd. null means
  # that it doesn't fit.
  u64 = rec {
    maxInt = 9223372036854775807;
    max = {
      half = maxInt;
      odd = 1;
    };
    fromInt = n: {
      half = n / 2;
      odd = lib.mod n 2;
    };
    less = a: b: a.half < b.half || a.half == b.half && a.odd < b.odd;
    # A string of decimal digits
    parse =
      s:
      let
        digits = elemAt (match "0*([0-9]+)" s) 0;
        n = stringLength digits;
        tens = if n == 1 then 0 else builtins.fromJSON (lib.substring 0 (n - 1) digits);
        ones = builtins.fromJSON (lib.substring (n - 1) 1 digits);
      in
      if n > 20 || n == 20 && digits > "18446744073709551615" then
        null
      else
        {
          half = tens * 5 + ones / 2;
          odd = lib.mod ones 2;
        };
    # A string of up to 16 hexadecimal digits
    parseHex =
      s:
      let
        n = stringLength s;
        rest = if n == 1 then 0 else lib.fromHexString (lib.substring 0 (n - 1) s);
        last = lib.fromHexString (lib.substring (n - 1) 1 s);
      in
      {
        half = rest * 8 + last / 2;
        odd = lib.mod last 2;
      };
    add =
      a: b:
      let
        carry = if a.odd + b.odd == 2 then 1 else 0;
      in
      if a == null || b == null || a.half > maxInt - b.half || a.half + b.half > maxInt - carry then
        null
      else
        {
          half = a.half + b.half + carry;
          odd = a.odd + b.odd - 2 * carry;
        };
    # By 1 or an even number
    times =
      unit: a:
      if unit == 1 || a == null then
        a
      else if a.half > maxInt / 2 || 2 * a.half + a.odd > maxInt / (unit / 2) then
        null
      else
        {
          half = (2 * a.half + a.odd) * (unit / 2);
          odd = 0;
        };
  };

  # The sum of numbers with units, such as `1h 30min` or `1G 512M`, as a u64.
  # `units` has the size of each, and that of a number without one as `""`.
  # `s` has to be well-formed. `fits` can refuse a part of it, given the number
  # of whole units, how many of them fit into 64 bits, and whether a fraction
  # follows.
  sumOfUnits =
    { units, fits }:
    let
      names = lib.sort (a: b: stringLength a > stringLength b) (
        filter (n: n != "") (builtins.attrNames units)
      );
      part = "([0-9]*)([.]([0-9]*))?[ \t]*(${lib.concatStringsSep "|" names})?";
      # Digit by digit, rounding each one down
      fraction =
        unit: digits:
        (foldl'
          (st: d: {
            place = st.place / 10;
            sum = u64.add st.sum (u64.fromInt (builtins.fromJSON d * st.place));
          })
          {
            place = unit / 10;
            sum = u64.fromInt 0;
          }
          (lib.stringToCharacters digits)
        ).sum;
      value =
        m:
        let
          whole = elemAt m 0;
          digits = elemAt m 2;
          unit = units.${if elemAt m 3 == null then "" else elemAt m 3};
          n = u64.parse (if whole == "" then "0" else whole);
          most = if unit == 1 then u64.max else u64.fromInt (u64.maxInt / (unit / 2));
        in
        if n == null || !(fits n most (digits != null && matches ".*[1-9].*" digits)) then
          null
        else
          u64.add (u64.times unit n) (if digits == null then u64.fromInt 0 else fraction unit digits);
    in
    s:
    foldl' (
      sum: m: if elemAt m 0 == "" && elemAt m 2 == null then sum else u64.add sum (value m)
    ) (u64.fromInt 0) (filter isList (split part s));

  # Walk quotes and escapes the way systemd's extract_first_word() does.
  # `cunescape` says whether backslash sequences must be valid C escapes.
  # `quotes` says whether quotes mean anything at all.
  # Returns null when fine, otherwise a message.
  quoteError =
    {
      cunescape,
      quotes ? true,
    }:
    s:
    let
      valid = matches ''\\([abfnrtvs"'\\]|x[0-9a-fA-F]{2}|[0-3][0-7]{2}|u[0-9a-fA-F]{4}|U[0-9a-fA-F]{8})'';
      step =
        st: tok:
        if st.error != null || isString tok then
          st
        else
          let
            t = elemAt tok 0;
          in
          if hasPrefix "\\" t then
            if cunescape && !valid t then
              st // { error = "invalid escape sequence `${t}` (write a literal backslash as `\\\\`)"; }
            else
              st
          else if !quotes then
            st
          else if st.quote == null then
            st // { quote = t; }
          else if st.quote == t then
            st // { quote = null; }
          else
            st;
      end = foldl' step {
        quote = null;
        error = null;
      } (split ''(\\(x[0-9a-fA-F]{2}|[0-7]{3}|u[0-9a-fA-F]{4}|U[0-9a-fA-F]{8}|.)|"|')'' s);
    in
    if end.error != null then
      end.error
    else if end.quote != null then
      "unbalanced ${end.quote} quote"
    else
      null;

  # Split into words honouring quotes, with the quotes removed. Escapes are
  # kept as written. Only meaningful once quoteError returned null.
  quotedWords = quotedWordsBy " \t\n";
  quotedWordsBy =
    separators: s:
    let
      step =
        st: tok:
        if isList tok then
          let
            t = elemAt tok 0;
          in
          if matches "[${separators}]+" t then
            if st.quote != null then
              st // { cur = st.cur + t; }
            else if st.open then
              st
              // {
                done = st.done ++ [ st.cur ];
                cur = "";
                open = false;
              }
            else
              st
          else if t == st.quote then
            st // { quote = null; }
          else if
            st.quote == null
            && elem t [
              "\""
              "'"
            ]
          then
            st
            // {
              quote = t;
              open = true;
            }
          else
            st
            // {
              cur = st.cur + t;
              open = true;
            }
        else if tok == "" then
          st
        else
          st
          // {
            cur = st.cur + tok;
            open = true;
          };
      end = foldl' step {
        done = [ ];
        cur = "";
        open = false;
        quote = null;
      } (split "([${separators}]+|\\\\.|\"|')" s);
    in
    end.done ++ (if end.open then [ end.cur ] else [ ]);

  # Closest candidate to `s`, or null when nothing is close.
  closest =
    candidates: s:
    let
      limit =
        if stringLength s < 6 then
          1
        else if stringLength s < 12 then
          2
        else
          3;
      s' = toLower s;
      near = filter (
        c:
        let
          d = stringLength c - stringLength s;
        in
        d <= limit && -d <= limit
      ) candidates;
      best = foldl' (
        acc: c:
        let
          d = lib.strings.levenshtein s' (toLower c);
        in
        if d <= limit && (acc == null || d < acc.d) then { inherit c d; } else acc
      ) null near;
    in
    if best == null then null else best.c;

  oneOf = lib.concatStringsSep ", ";
  didYouMean =
    candidates: s:
    let
      c = closest candidates s;
    in
    if c == null then "" else "; did you mean `${c}`?";
}
