import Foundation

/// HTML character references: the 252 names of HTML 4, the HTML 5 names that books use, and numbers.
enum Entities {
    private static let names: [Substring: Unicode.Scalar] = {
        let list = (table + " " + html5).split(whereSeparator: \.isWhitespace)
        return Dictionary(stride(from: 0, to: list.count, by: 2).map { (list[$0], Unicode.Scalar(UInt32(list[$0 + 1])!)!) }, uniquingKeysWith: { first, _ in first })
    }()

    static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = "", rest = Substring(s)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            rest = rest[rest.index(after: amp)...]
            guard let end = rest.prefix(32).firstIndex(of: ";"), let scalar = scalar(rest[..<end]) else { out += "&"; continue }
            out.unicodeScalars.append(scalar)
            rest = rest[rest.index(after: end)...]
        }
        return out + rest
    }

    private static func scalar(_ name: Substring) -> Unicode.Scalar? {
        guard name.hasPrefix("#") else { return names[name] }
        let digits = name.dropFirst()
        let code = digits.lowercased().hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
        return code.flatMap(Unicode.Scalar.init)
    }

    /// HTML 5 names that are not in HTML 4.
    private static let html5 = """
        apos 39 hairsp 8202 ThinSpace 8201 VeryThinSpace 8202 NonBreakingSpace 160 ZeroWidthSpace 8203 numsp 8199 puncsp 8200
        emsp13 8196 emsp14 8197 dash 8208 hyphen 8208 horbar 8213 bullet 8226 nldr 8229 mldr 8230 lsquor 8218 rsquor 8217
        ldquor 8222 rdquor 8221 OpenCurlyQuote 8216 CloseCurlyQuote 8217 OpenCurlyDoubleQuote 8220 CloseCurlyDoubleQuote 8221
        half 189 frac13 8531 frac23 8532 frac15 8533 frac18 8539 frac38 8540 frac58 8541 frac78 8542
        lbrack 91 rbrack 93 lpar 40 rpar 41 comma 44 period 46 colon 58 semi 59 excl 33 quest 63 num 35 dollar 36 percnt 37
        ast 42 plus 43 equals 61 commat 64 lowbar 95 grave 96 lcub 123 rcub 125 verbar 124 vert 124 bsol 92 sol 47
        Tab 9 NewLine 10 check 10003 cross 10007 star 9734 starf 9733 phone 9742 male 9794 female 9792 sung 9834
        copysr 8471 incare 8453 numero 8470 trade 8482 TRADE 8482 COPY 169 REG 174 AMP 38 LT 60 GT 62 QUOT 34
        Amacr 256 amacr 257 Abreve 258 abreve 259 Aogon 260 aogon 261 Cacute 262 cacute 263 Ccaron 268 ccaron 269
        Dcaron 270 dcaron 271 Emacr 274 emacr 275 Eogon 280 eogon 281 Ecaron 282 ecaron 283 Gbreve 286 gbreve 287
        Imacr 298 imacr 299 Lstrok 321 lstrok 322 Nacute 323 nacute 324 Ncaron 327 ncaron 328 Omacr 332 omacr 333
        Rcaron 344 rcaron 345 Sacute 346 sacute 347 Scedil 350 scedil 351 Tcaron 356 tcaron 357 Umacr 362 umacr 363
        Uring 366 uring 367 Zacute 377 zacute 378 Zdot 379 zdot 380 Zcaron 381 zcaron 382 imath 305 inodot 305
        """

    private static let table = """
        AElig 198 Aacute 193 Acirc 194 Agrave 192 Alpha 913 Aring 197 Atilde 195 Auml 196 Beta 914 Ccedil 199 Chi 935
        Dagger 8225 Delta 916 ETH 208 Eacute 201 Ecirc 202 Egrave 200 Epsilon 917 Eta 919 Euml 203 Gamma 915 Iacute 205
        Icirc 206 Igrave 204 Iota 921 Iuml 207 Kappa 922 Lambda 923 Mu 924 Ntilde 209 Nu 925 OElig 338 Oacute 211 Ocirc 212
        Ograve 210 Omega 937 Omicron 927 Oslash 216 Otilde 213 Ouml 214 Phi 934 Pi 928 Prime 8243 Psi 936 Rho 929 Scaron 352
        Sigma 931 THORN 222 Tau 932 Theta 920 Uacute 218 Ucirc 219 Ugrave 217 Upsilon 933 Uuml 220 Xi 926 Yacute 221
        Yuml 376 Zeta 918 aacute 225 acirc 226 acute 180 aelig 230 agrave 224 alefsym 8501 alpha 945 amp 38 and 8743
        ang 8736 aring 229 asymp 8776 atilde 227 auml 228 bdquo 8222 beta 946 brvbar 166 bull 8226 cap 8745 ccedil 231
        cedil 184 cent 162 chi 967 circ 710 clubs 9827 cong 8773 copy 169 crarr 8629 cup 8746 curren 164 dArr 8659
        dagger 8224 darr 8595 deg 176 delta 948 diams 9830 divide 247 eacute 233 ecirc 234 egrave 232 empty 8709 emsp 8195
        ensp 8194 epsilon 949 equiv 8801 eta 951 eth 240 euml 235 euro 8364 exist 8707 fnof 402 forall 8704 frac12 189
        frac14 188 frac34 190 frasl 8260 gamma 947 ge 8805 gt 62 hArr 8660 harr 8596 hearts 9829 hellip 8230 iacute 237
        icirc 238 iexcl 161 igrave 236 image 8465 infin 8734 int 8747 iota 953 iquest 191 isin 8712 iuml 239 kappa 954
        lArr 8656 lambda 955 lang 9001 laquo 171 larr 8592 lceil 8968 ldquo 8220 le 8804 lfloor 8970 lowast 8727 loz 9674
        lrm 8206 lsaquo 8249 lsquo 8216 lt 60 macr 175 mdash 8212 micro 181 middot 183 minus 8722 mu 956 nabla 8711 nbsp 160
        ndash 8211 ne 8800 ni 8715 not 172 notin 8713 nsub 8836 ntilde 241 nu 957 oacute 243 ocirc 244 oelig 339 ograve 242
        oline 8254 omega 969 omicron 959 oplus 8853 or 8744 ordf 170 ordm 186 oslash 248 otilde 245 otimes 8855 ouml 246
        para 182 part 8706 permil 8240 perp 8869 phi 966 pi 960 piv 982 plusmn 177 pound 163 prime 8242 prod 8719 prop 8733
        psi 968 quot 34 rArr 8658 radic 8730 rang 9002 raquo 187 rarr 8594 rceil 8969 rdquo 8221 real 8476 reg 174
        rfloor 8971 rho 961 rlm 8207 rsaquo 8250 rsquo 8217 sbquo 8218 scaron 353 sdot 8901 sect 167 shy 173 sigma 963
        sigmaf 962 sim 8764 spades 9824 sub 8834 sube 8838 sum 8721 sup 8835 sup1 185 sup2 178 sup3 179 supe 8839 szlig 223
        tau 964 there4 8756 theta 952 thetasym 977 thinsp 8201 thorn 254 tilde 732 times 215 trade 8482 uArr 8657 uacute 250
        uarr 8593 ucirc 251 ugrave 249 uml 168 upsih 978 upsilon 965 uuml 252 weierp 8472 xi 958 yacute 253 yen 165 yuml 255
        zeta 950 zwj 8205 zwnj 8204
        """
}
