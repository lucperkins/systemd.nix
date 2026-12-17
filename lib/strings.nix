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

  # Decimal or 0x-prefixed string to integer; null if it isn't one or can't fit.
  toInt =
    s:
    let
      m = match "[+]?0*([0-9]+)" s;
      hex = match "[+]?0x0*([0-9a-fA-F]+)" s;
    in
    if m != null && stringLength (elemAt m 0) <= 18 then
      builtins.fromJSON (elemAt m 0)
    else if hex != null && stringLength (elemAt hex 0) <= 15 then
      lib.fromHexString (elemAt hex 0)
    else
      null;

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
  quotedWords =
    s:
    let
      step =
        st: tok:
        if isList tok then
          let
            t = elemAt tok 0;
          in
          if matches "[ \t\n]+" t then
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
      } (split "([ \t\n]+|\\\\.|\"|')" s);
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
