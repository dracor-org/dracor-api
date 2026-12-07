"""
Tests of the full-text search (/search) against the test corpus.
"""

import pytest

from conftest import CORPUS


def search(api, **params):
    response = api.search(**params)
    assert response.status_code == 200, response.text
    return response.json()


def plays(result):
    return {hit["play"] for hit in result["hits"]}


def occurrences(result):
    return [occurrence for hit in result["hits"] for occurrence in hit["kwic"]]


# Queries


def test_term(api):
    result = search(api, q="Tod", corpus=CORPUS, limit=100)
    # speeches of Emilia Galotti containing "Tod" (but not "Todes" etc.)
    assert result["totalHits"] == 9
    assert plays(result) == {"lessing-emilia-galotti"}
    assert len(result["hits"]) == 9
    assert all(o["match"].lower() == "tod" for o in occurrences(result))


def test_case_insensitive(api):
    assert search(api, q="tod", corpus=CORPUS)["totalHits"] == 9
    assert search(api, q="TOD", corpus=CORPUS)["totalHits"] == 9


def test_several_occurrences_in_one_hit(api):
    result = search(api, q="tomorrow", corpus=CORPUS, limit=100)
    assert result["totalHits"] == 6
    # "To-morrow, and to-morrow, and to-morrow" counts as one speech
    assert len(occurrences(result)) > result["totalHits"]


def test_phrase(api):
    result = search(api, q='"tomorrow and tomorrow"', corpus=CORPUS)
    assert result["totalHits"] == 1
    assert plays(result) == {"shakespeare-macbeth"}


def test_no_stopwords(api):
    # the default analyzer of eXist-db would drop English stopwords
    result = search(api, q="the", corpus=CORPUS, play="shakespeare-macbeth")
    assert result["totalHits"] > 200


def test_wildcard_cyrillic(api):
    result = search(api, q="ревизор*", corpus=CORPUS, limit=100)
    assert result["totalHits"] == 15
    assert plays(result) == {"gogol-revizor"}
    assert all(o["match"].lower().startswith("ревизор") for o in occurrences(result))


def test_boolean(api):
    both = search(api, q="Tod AND Prinz", corpus=CORPUS)["totalHits"]
    without = search(api, q="Tod NOT Prinz", corpus=CORPUS)["totalHits"]
    assert both + without == 9


def test_proximity_highlights_terms(api):
    # eXist-db doesn't highlight non-adjacent words of proximity queries;
    # the search finds them itself
    result = search(api, q='"tomorrow day"~10', corpus=CORPUS, limit=100)
    assert result["totalHits"] > 0
    for hit in result["hits"]:
        assert hit["kwic"], hit["ref"]


def test_no_hits(api):
    result = search(api, q="Hallodri", corpus=CORPUS)
    assert result["totalHits"] == 0
    assert result["hits"] == []
    assert result["corpora"] == []


# Filters


def test_play_by_name_and_id(api):
    by_name = search(api, q="Tod", corpus=CORPUS, play="lessing-emilia-galotti")
    play_id = by_name["hits"][0]["id"]
    by_id = search(api, q="Tod", play=play_id)
    assert by_name["totalHits"] == by_id["totalHits"] == 9


def test_type_stage(api):
    result = search(api, q="ab", corpus=CORPUS, type="stage", limit=100)
    assert result["totalHits"] > 0
    for hit in result["hits"]:
        assert hit["type"] == "stage"
        # stage directions inside speeches cite the speech and keep its speakers
        if hit["citeType"] == "speech":
            assert hit["speakers"]
        else:
            assert hit["citeType"] == "stage_direction"
            assert "speakers" not in hit


def test_stage_inside_speech_is_not_speech(api):
    # "в сторону" (aside) only occurs in stage directions, 29 of them inside
    # speeches
    assert search(api, q="сторону", corpus=CORPUS, type="sp")["totalHits"] == 0
    stage = search(api, q="сторону", corpus=CORPUS, type="stage", limit=100)
    assert stage["totalHits"] == 30
    cite_types = [hit["citeType"] for hit in stage["hits"]]
    assert cite_types.count("speech") == 29
    assert search(api, q="сторону", corpus=CORPUS)["totalHits"] == 30


def test_speaker_not_searched(api):
    # Marinelli speaks often, but speaker labels aren't searched, so every
    # hit has his name in the text of the speech
    result = search(api, q="Marinelli", corpus=CORPUS, type="sp", limit=100)
    assert 0 < result["totalHits"] < 100
    for hit in result["hits"]:
        assert any(o["match"] == "Marinelli" for o in hit["kwic"]), hit["ref"]


def test_sex(api):
    result = search(api, q="the", corpus=CORPUS, play="shakespeare-macbeth",
                    sex="FEMALE", limit=100)
    assert result["totalHits"] > 0
    for hit in result["hits"]:
        assert any(s.get("sex") == "FEMALE" for s in hit["speakers"])
    total = search(api, q="the", corpus=CORPUS, play="shakespeare-macbeth")
    assert result["totalHits"] < total["totalHits"]


def test_sex_with_stage_directions(api):
    # with sex, stage directions count when they are inside a speech of a
    # speaker of that sex; together they make up the search without type
    kw = dict(q="сторону", corpus=CORPUS, sex="MALE", limit=100)
    stage = search(api, type="stage", **kw)
    assert stage["totalHits"] > 0
    for hit in stage["hits"]:
        assert hit["citeType"] == "speech"
        assert any(s.get("sex") == "MALE" for s in hit["speakers"])
    speeches = search(api, type="sp", **kw)
    both = search(api, **kw)
    assert both["totalHits"] == stage["totalHits"] + speeches["totalHits"]
    all_stage = search(api, q="сторону", corpus=CORPUS, type="stage")
    assert stage["totalHits"] < all_stage["totalHits"]


# Paging


def test_paging(api):
    first = search(api, q="the", corpus=CORPUS, limit=5)
    second = search(api, q="the", corpus=CORPUS, limit=5, offset=5)
    assert len(first["hits"]) == len(second["hits"]) == 5
    assert first["totalHits"] == second["totalHits"]
    refs = [(h["id"], h["ref"]) for h in first["hits"] + second["hits"]]
    assert len(set(refs)) == 10
    whole = search(api, q="the", corpus=CORPUS, limit=10)
    assert refs == [(h["id"], h["ref"]) for h in whole["hits"]]


def test_offset_beyond_end(api):
    result = search(api, q="Tod", corpus=CORPUS, offset=100)
    assert result["totalHits"] == 9
    assert result["hits"] == []


# Hits


def test_hit_properties(api):
    result = search(api, q="Tod", corpus=CORPUS, limit=1)
    hit = result["hits"][0]
    play = api.get(f"/corpora/{CORPUS}/plays/{hit['play']}").json()
    assert hit["corpus"] == CORPUS
    assert hit["id"] == play["id"]
    assert hit["title"] == play["title"]
    assert hit["yearNormalized"] == play["yearNormalized"]
    assert hit["commit"] == play["commit"]
    assert [a["name"] for a in hit["authors"]] == [a["name"] for a in play["authors"]]
    assert hit["type"] == "sp"
    assert hit["citeType"] == "speech"
    assert [s["type"] for s in hit["segments"]] == ["act", "scene"]
    speaker = hit["speakers"][0]
    characters = {c["id"]: c for c in play["characters"]}
    assert speaker["id"] in characters
    assert speaker["sex"] == characters[speaker["id"]]["sex"]
    occurrence = hit["kwic"][0]
    assert set(occurrence) == {"left", "match", "right"}


def test_corpus_state(api):
    result = search(api, q="Tod", corpus=CORPUS)
    corpus = api.get(f"/corpora/{CORPUS}").json()
    assert result["corpora"] == [
        {
            key: corpus[key]
            for key in ("name", "commit", "licence", "licenceUrl")
            if key in corpus
        }
        | {"uri": result["corpora"][0]["uri"]}
    ]
    assert result["corpora"][0]["uri"].endswith("/" + CORPUS)


def test_refs_resolve_in_dts(api):
    """Every hit's ref is a CitableUnit of the DTS Navigation endpoint."""
    for params in (
        {"q": "the", "type": "sp"},
        {"q": "ab", "type": "stage"},
        {"q": "ревизор*"},
    ):
        for hit in search(api, corpus=CORPUS, limit=30, **params)["hits"]:
            response = api.get_url(hit["navigation"])
            assert response.status_code == 200, hit["navigation"]
            ref = response.json()["ref"]
            assert ref["identifier"] == hit["ref"]
            assert ref["citeType"] == hit["citeType"]
            document = api.get_url(hit["document"])
            assert document.status_code == 200, hit["document"]


# Filters on play metadata and speakers


def test_summary_counts(api):
    result = search(api, q="the OR Tod", corpus=CORPUS)
    assert (result["plays"], result["authors"]) == (2, 2)
    one = search(api, q="Tod", corpus=CORPUS)
    assert (one["plays"], one["authors"]) == (1, 1)


def test_author_filter(api):
    result = search(api, q="the", corpus=CORPUS, author="shakesp", limit=100)
    assert plays(result) == {"shakespeare-macbeth"}
    assert result["query"]["author"] == "shakesp"
    assert search(api, q="the", corpus=CORPUS, author="nobody")["totalHits"] == 0


def test_title_filter(api):
    result = search(api, q="the", corpus=CORPUS, title="MACBETH", limit=100)
    assert plays(result) == {"shakespeare-macbeth"}


def test_year_filter(api):
    # Macbeth 1606, Emilia Galotti 1772, Revizor 1836, Fröken Julie 1888
    early = search(api, q="the", corpus=CORPUS, yearTo=1700, limit=100)
    assert plays(early) == {"shakespeare-macbeth"}
    assert early["query"]["yearTo"] == 1700
    late = search(api, q="the", corpus=CORPUS, yearFrom=1700, limit=100)
    assert "shakespeare-macbeth" not in plays(late)
    assert early["totalHits"] + late["totalHits"] == search(
        api, q="the", corpus=CORPUS
    )["totalHits"]


def test_speaker_filter(api):
    kw = dict(q="the", corpus=CORPUS, play="shakespeare-macbeth", limit=100)
    by_id = search(api, speaker="LadyMacbeth_Mac", **kw)
    assert by_id["totalHits"] > 0
    for hit in by_id["hits"]:
        assert "LadyMacbeth_Mac" in [s["id"] for s in hit["speakers"]]
    # names containing "lady mac": Lady Macbeth, Lady Macduff, and the
    # doctor and gentlewoman "attending upon Lady Macbeth"
    by_name = search(api, speaker="lady mac", **kw)
    assert by_name["totalHits"] > by_id["totalHits"]


# Facets


def facets(api, **params):
    response = api.get("/search/facets", params=params)
    assert response.status_code == 200, response.text
    return response.json()


def test_facet_play_matches_search(api):
    result = facets(api, q="the", corpus=CORPUS, facet="play")
    total = search(api, q="the", corpus=CORPUS)["totalHits"]
    assert result["totalHits"] == total
    assert sum(v["hits"] for v in result["values"]) == total
    hits = [v["hits"] for v in result["values"]]
    assert hits == sorted(hits, reverse=True)
    macbeth = next(v for v in result["values"] if v["play"] == "shakespeare-macbeth")
    assert macbeth["value"] == "test000003"
    assert macbeth["label"] == "Macbeth"
    assert macbeth["corpus"] == CORPUS
    assert macbeth["words"] > 10000
    only = search(api, q="the", corpus=CORPUS, play="shakespeare-macbeth")
    assert macbeth["hits"] == only["totalHits"]


def test_facet_decade_lists_all_decades(api):
    result = facets(api, q="Tod", corpus=CORPUS, facet="decade")
    values = [v["value"] for v in result["values"]]
    # every play's decade, in order, with hits only in Emilia Galotti's
    assert values == ["1600", "1770", "1830", "1880"]
    assert [v["hits"] for v in result["values"]] == [0, 9, 0, 0]
    assert result["values"][1]["label"] == "1770s"
    assert all(v["words"] > 0 for v in result["values"])


def test_facet_type_and_sex_add_up(api):
    kw = dict(q="сторону", corpus=CORPUS)
    by_type = {v["value"]: v["hits"] for v in facets(api, facet="type", **kw)["values"]}
    assert by_type == {"stage": 30}
    by_sex = {v["value"]: v["hits"] for v in facets(api, facet="sex", **kw)["values"]}
    # one stage direction stands outside any speech
    assert by_sex[""] == 1
    male = search(api, sex="MALE", **kw)["totalHits"]
    assert by_sex["MALE"] == male


def test_facet_speaker(api):
    result = facets(api, q="the", corpus=CORPUS, play="shakespeare-macbeth",
                    facet="speaker", limit=5)
    assert len(result["values"]) == 5
    top = result["values"][0]
    assert top["play"] == "shakespeare-macbeth" and top["id"] == "test000003"
    filtered = search(api, q="the", corpus=CORPUS, play="shakespeare-macbeth",
                      speaker=top["value"])
    assert filtered["totalHits"] == top["hits"]


def test_facet_author_and_corpus(api):
    result = facets(api, q="the", corpus=CORPUS, facet="author", limit=1)
    assert len(result["values"]) == 1
    assert result["values"][0]["label"] == "Shakespeare, William"
    corpus = facets(api, q="the", corpus=CORPUS, facet="corpus")["values"]
    assert [v["value"] for v in corpus] == [CORPUS]


# Collocations


def test_collocations(api):
    response = api.get("/search/collocations",
                       params={"q": "the", "corpus": CORPUS, "window": 3})
    assert response.status_code == 200, response.text
    result = response.json()
    assert result["window"] == 3
    assert 0 < result["sampledHits"] <= 300
    words = [c["word"] for c in result["collocates"]]
    assert words and "the" not in words
    scores = [c["score"] for c in result["collocates"]]
    assert scores == sorted(scores, reverse=True)
    assert all(c["count"] >= 3 for c in result["collocates"])


# Errors


@pytest.mark.parametrize(
    "params, status",
    [
        ({}, 400),
        ({"q": ""}, 400),
        ({"q": "("}, 400),
        ({"q": "Tod", "type": "speech"}, 400),
        ({"q": "Tod", "sex": "female-ish"}, 400),
        ({"q": "Tod", "type": ""}, 400),
        ({"q": "Tod", "sex": ""}, 400),
        ({"q": "Tod", "limit": ""}, 400),
        ({"q": "Tod", "offset": ""}, 400),
        ({"q": "Tod", "yearFrom": "1800s"}, 400),
        ({"q": "Tod", "yearTo": ""}, 400),
        ({"q": "Tod", "limit": "0"}, 400),
        ({"q": "Tod", "limit": "101"}, 400),
        ({"q": "Tod", "limit": "ten"}, 400),
        ({"q": "Tod", "offset": "-1"}, 400),
        ({"q": "Tod", "corpus": "no-such-corpus"}, 404),
        ({"q": "Tod", "corpus": CORPUS, "play": "no-such-play"}, 404),
        ({"q": "Tod", "play": "no-such-id"}, 404),
        ({"q": "Tod", "corpus": CORPUS, "play": "\u00e9/../x"}, 404),
    ],
)
def test_errors(api, params, status):
    response = api.search(**params)
    assert response.status_code == status, response.text
    assert "error" in response.json()


@pytest.mark.parametrize(
    "path, params, status",
    [
        ("/search/facets", {"q": "Tod"}, 400),
        ("/search/facets", {"q": "Tod", "facet": "genre"}, 400),
        ("/search/facets", {"q": "Tod", "facet": "play", "limit": "0"}, 400),
        ("/search/facets", {"facet": "play"}, 400),
        ("/search/facets", {"q": "(", "facet": "play"}, 400),
        ("/search/collocations", {"q": "Tod", "window": "11"}, 400),
        ("/search/collocations", {"q": "Tod", "corpus": "no-such-corpus"}, 404),
    ],
)
def test_other_errors(api, path, params, status):
    response = api.get(path, params=params)
    assert response.status_code == status, response.text
