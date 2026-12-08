"""
Tests of how the language of a play and of a corpus is determined (see
dracor-org/dracor-schema#209).

The language of a play is the `xml:lang` of `text/body` or its closest
ancestor, otherwise the first language in `langUsage` of the play. Other
elements inherit the nearest `xml:lang` with the same fallback. The languages
of a corpus are those in `langUsage` of its corpus.xml. In OAI-PMH, where they
are normalized to ISO 639-3, the languages of its plays are used without them.
"""

import time
import xml.etree.ElementTree as ET
from urllib.parse import urlparse

import pytest

from conftest import PLAY_NAME, store_corpus_xml

DRACOR_ID = "scr000001"
TEI_NS = "http://www.tei-c.org/ns/1.0"
DC_NS = "http://purl.org/dc/elements/1.1/"
RDF_NS = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
RDFS_NS = "http://www.w3.org/2000/01/rdf-schema#"
XML_LANG = "{http://www.w3.org/XML/1998/namespace}lang"


def lang_attr(lang):
    return "" if lang is None else f' xml:lang="{lang}"'


def make_play(
    tei=None,
    header=None,
    text=None,
    body=None,
    lang_usage=(),
    list_person=None,
    dracor_id=DRACOR_ID,
):
    """A play with xml:lang on the given elements and the langUsage languages."""
    languages = "".join(f'<language ident="{ident}"/>' for ident in lang_usage)
    lang_usage_el = f"<langUsage>{languages}</langUsage>" if lang_usage else ""
    return f"""<TEI xmlns="{TEI_NS}" xml:id="{dracor_id}"{lang_attr(tei)}>
  <teiHeader{lang_attr(header)}>
    <fileDesc>
      <titleStmt>
        <title>A Language Test</title>
        <author>Anne Nonymous</author>
      </titleStmt>
      <publicationStmt><publisher>DraCor</publisher></publicationStmt>
      <sourceDesc><bibl>DraCor API tests</bibl></sourceDesc>
    </fileDesc>
    <profileDesc>
      {lang_usage_el}
      <particDesc>
        <listPerson{lang_attr(list_person)}>
          <person xml:id="alice"><persName>Alice</persName></person>
          <person xml:id="bob"><persName>Bob</persName></person>
        </listPerson>
      </particDesc>
    </profileDesc>
  </teiHeader>
  <text{lang_attr(text)}>
    <front>
      <castList><head>Cast</head></castList>
    </front>
    <body{lang_attr(body)}>
      <div type="scene">
        <head>Scene One</head>
        <sp who="#alice"><speaker>Alice</speaker><p>Hello, Bob.</p></sp>
        <sp who="#bob"><speaker>Bob</speaker><p>Hello, Alice.</p></sp>
      </div>
    </body>
  </text>
</TEI>""".encode()


def put_play(api, corpus, tei, name=PLAY_NAME):
    response = api.put_tei(corpus, name, tei)
    assert response.status_code == 200, response.text
    return f"/corpora/{corpus}/plays/{name}"


def dts_corpus(api):
    """The DTS collection object of the throwaway corpus."""
    corpora = api.get("/dts/collection").json()["member"]
    return next(m for m in corpora if m["title"] == "Scratch Corpus")


def dts_resource(api):
    """The DTS resource object of the play in the throwaway corpus."""
    corpus_id = dts_corpus(api)["@id"]
    collection = api.get("/dts/collection", params={"id": corpus_id})
    assert collection.status_code == 200, collection.text
    return collection.json()["member"][0]


def unit_languages(api, resource_id):
    """The languages of the titles of the citable units by their identifier."""
    response = api.get("/dts/navigation", params={"resource": resource_id, "down": -1})
    assert response.status_code == 200, response.text
    return {
        unit["identifier"]: unit["dublinCore"]["title"][0].get("lang")
        for unit in response.json()["member"]
        if "dublinCore" in unit
    }


def synced_rdf(api, play):
    """The RDF of a play once the sync job has stored it.

    A failed sync is retried after a minute, e.g. when the metrics service is
    slow on its first request after the stack has started, so this waits for
    two minutes.
    """
    for _ in range(120):
        response = api.get(play + "/rdf")
        if (
            response.status_code == 200
            and response.headers.get("X-Accel-Expires") != "0"
        ):
            return ET.fromstring(response.content)
        time.sleep(1)
    pytest.fail(f"RDF of {play} not synced after 2 minutes")


def character_labels(rdf, character):
    """The rdfs:label elements of a character in the RDF of a play."""
    return [
        description.find(f"{{{RDFS_NS}}}label")
        for description in rdf.iter(f"{{{RDF_NS}}}Description")
        if description.get(f"{{{RDF_NS}}}about", "").endswith(f"/character/{character}")
    ]


def corpus_xml(corpus, lang_usage):
    """A corpus.xml with the given langUsage languages."""
    languages = "".join(f'<language ident="{ident}"/>' for ident in lang_usage)
    return f"""<teiHeader xmlns="{TEI_NS}">
  <fileDesc>
    <titleStmt><title>Scratch Corpus</title></titleStmt>
    <publicationStmt>
      <publisher>DraCor</publisher>
      <idno>{corpus}</idno>
    </publicationStmt>
  </fileDesc>
  <profileDesc><langUsage>{languages}</langUsage></profileDesc>
</teiHeader>"""


def oai_languages(api, corpus):
    identifier = f"oai:{urlparse(api.base).hostname}:{corpus}"
    response = api.get(
        "/oai",
        params={
            "verb": "GetRecord",
            "identifier": identifier,
            "metadataPrefix": "oai_dc",
        },
    )
    assert response.status_code == 200, response.text
    root = ET.fromstring(response.content)
    return [el.text for el in root.iter(f"{{{DC_NS}}}language")]


# The language of a play

PLAYS = {
    "tei": ({"tei": "de"}, "de"),
    "text": ({"tei": "en", "text": "la"}, "la"),
    "body": ({"tei": "en", "body": "la"}, "la"),
    "text-over-lang-usage": ({"text": "la", "lang_usage": ["fr"]}, "la"),
    "lang-usage": ({"lang_usage": ["fr", "de"]}, "fr"),
    "empty-tei-lang": ({"tei": "", "lang_usage": ["fr"]}, "fr"),
    "empty-ident": ({"lang_usage": ["", "fr"]}, "fr"),
    "none": ({}, None),
}


@pytest.mark.parametrize("langs,expected", PLAYS.values(), ids=PLAYS.keys())
def test_dts_play_language(api, corpus, langs, expected):
    put_play(api, corpus, make_play(**langs))
    dublin_core = dts_resource(api)["dublinCore"]
    assert dublin_core.get("language") == ([expected] if expected else None)


@pytest.mark.parametrize("langs,expected", PLAYS.values(), ids=PLAYS.keys())
def test_play_language(api, corpus, langs, expected):
    play = put_play(api, corpus, make_play(**langs))
    assert api.get(play).json().get("language") == expected
    listed = api.get(f"/corpora/{corpus}").json()["plays"][0]
    assert listed.get("language") == expected
    metadata = api.get(f"/corpora/{corpus}/metadata").json()[0]
    assert metadata.get("language") == expected


@pytest.mark.parametrize(
    "langs,front,body",
    [
        ({"tei": "de", "body": "la"}, "de", "la"),
        ({"text": "de", "body": "la"}, "de", "la"),
        ({"body": "la", "lang_usage": ["fr"]}, "fr", "la"),
        ({"tei": "", "lang_usage": ["fr"]}, "fr", "fr"),
        ({}, None, None),
    ],
    ids=["tei", "text", "lang-usage", "empty-tei-lang", "none"],
)
def test_dts_unit_language(api, corpus, langs, front, body):
    # units inherit the nearest xml:lang, which may differ from the play's
    put_play(api, corpus, make_play(**langs))
    languages = unit_languages(api, dts_resource(api)["@id"])
    assert languages["front/castList[1]"] == front
    assert languages["body/div[1]"] == body


@pytest.mark.parametrize(
    "langs,english",
    [
        ({"tei": "en"}, True),
        ({"tei": "de", "text": "en"}, True),
        ({"tei": "en", "text": "de"}, False),
        ({"lang_usage": ["en"]}, True),
    ],
    ids=["tei", "text", "text-over-tei", "lang-usage"],
)
def test_english_title(api, corpus, langs, english):
    # an untagged title counts as English if the play is in English
    put_play(api, corpus, make_play(**langs))
    play = api.get(f"/corpora/{corpus}").json()["plays"][0]
    assert play.get("titleEn") == ("A Language Test" if english else None)


@pytest.mark.parametrize(
    "langs,expected",
    [
        ({"tei": "en", "body": "de", "list_person": "la"}, "la"),
        ({"tei": "en", "body": "de"}, "en"),
        ({"body": "de", "lang_usage": ["fr"]}, "fr"),
        ({}, None),
    ],
    ids=["list-person", "tei", "lang-usage", "none"],
)
def test_rdf_character_label_language(api, corpus, langs, expected):
    # character names inherit the nearest xml:lang, not the play language
    play = put_play(api, corpus, make_play(**langs))
    rdf = synced_rdf(api, play)
    labels = character_labels(rdf, "alice")
    assert len(labels) == 1
    assert labels[0].text == "Alice"
    assert labels[0].get(XML_LANG) == expected


def test_header_and_text_languages(api, corpus):
    # as in IbsDraCor: a Norwegian header, a Dano-Norwegian text
    play = put_play(
        api, corpus, make_play(header="no", text="da-NO", lang_usage=["da-NO", "no"])
    )
    resource = dts_resource(api)
    assert resource["dublinCore"]["language"] == ["da-NO"]
    languages = unit_languages(api, resource["@id"])
    assert languages["front/castList[1]"] == "da-NO"
    assert languages["body/div[1]"] == "da-NO"
    # the characters are listed in the header
    rdf = synced_rdf(api, play)
    labels = character_labels(rdf, "alice")
    assert [label.get(XML_LANG) for label in labels] == ["no"]
    assert oai_languages(api, corpus) == ["dan"]


# The languages of a corpus


def test_oai_languages_from_plays(api, corpus):
    # the most frequent first
    put_play(api, corpus, make_play(tei="la", dracor_id="scr000001"), "alpha")
    put_play(api, corpus, make_play(text="de", dracor_id="scr000002"), "beta")
    put_play(api, corpus, make_play(body="de", dracor_id="scr000003"), "gamma")
    put_play(api, corpus, make_play(lang_usage=["fr"], dracor_id="scr000004"), "delta")
    assert oai_languages(api, corpus) == ["deu", "fra", "lat"]


def test_oai_languages_from_corpus_lang_usage(api, rest, corpus):
    # in document order, regardless of the languages of the plays
    put_play(api, corpus, make_play(tei="de"))
    store_corpus_xml(rest, corpus, corpus_xml(corpus, ["la", "de", "la", "en"]))
    assert oai_languages(api, corpus) == ["lat", "deu", "eng"]


def test_oai_languages_unrecognized_lang_usage(api, rest, corpus):
    # without a recognized code in langUsage the plays are used
    put_play(api, corpus, make_play(tei="de"))
    store_corpus_xml(rest, corpus, corpus_xml(corpus, ["xx-invalid"]))
    assert oai_languages(api, corpus) == ["deu"]


def test_corpus_languages(api, rest, corpus):
    # as encoded, in document order and without duplicates or empty values
    store_corpus_xml(rest, corpus, corpus_xml(corpus, ["de", "la", " de ", ""]))
    corpora = {c["name"]: c for c in api.get("/corpora").json()}
    assert corpora[corpus]["languages"] == ["de", "la"]
    assert api.get(f"/corpora/{corpus}").json()["languages"] == ["de", "la"]
    assert dts_corpus(api)["dublinCore"] == {"language": ["de", "la"]}


def test_corpus_without_languages(api, corpus):
    # the languages of the plays are not used
    put_play(api, corpus, make_play(tei="de"))
    corpora = {c["name"]: c for c in api.get("/corpora").json()}
    assert "languages" not in corpora[corpus]
    assert "languages" not in api.get(f"/corpora/{corpus}").json()
    assert "dublinCore" not in dts_corpus(api)
