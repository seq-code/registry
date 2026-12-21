const perseus = "https://www.perseus.tufts.edu/hopper/";
// Perseus doesn't allow cross-origin requests, so lookups go through the
// Registry (see DictionaryController)
const proxy = "/dictionary/";

// Word to look up for an etymology particle (without hyphens marking
// prefixes or suffixes), or null if it isn't a single word
function dictionary_word(part) {
  var word = (part || "").trim().replace(/^-+|-+$/g, "");
  return /^[\p{L}]{1,40}$/u.test(word) ? word : null;
}

// Error message of a failed lookup, as reported by the Registry
function dictionary_error(xhr) {
  var json = xhr.responseJSON;
  if (json && json.error) return json.error;
  if (xhr.status == 429) return "Too many lookups, please wait a minute";
  return "The dictionary service is unavailable";
}

function dictionary_error_html(message) {
  return $('<span class="text-danger ml-4"></span>').text(message);
}

function flash_modal(dict_id, target) {
  var modal = $("#" + dict_id);
  const tgt_classes = "text-white bg-info";
  target.addClass(tgt_classes);
  modal.fadeOut(100, function() {
    modal.fadeIn(800, function() { target.removeClass(tgt_classes); });
  });
}

function dictionary_search(dict_id, comp) {
  var select = "[data-behavior='dictionary'][data-id='" + dict_id + "']";
  var modal_body = $("#" + dict_id + " div.modal-body");
  var part = $(select + " #name_etymology_" + comp + "_particle").val();
  var spinner = '<i class="fas fa-spinner fa-spin mr-1"> <i>';
  // The particle may come from a saved etymology, so it's always text
  var definition = $("<div class='definition mb-3'></div>")
    .text("Looking up " + part + "...");
  definition.prepend(spinner);
  var grammar = $("<div class='analyses'></div>")
    .text("Analysing " + part + "...");
  grammar.prepend(spinner);
  var footer = $("<div></div>");
  footer.append("<hr/>");
  footer.append("Service provided by <a href='" + perseus + "' " +
    "target='_blank'>Perseus Digital Library</a><br/>");
  footer.append("<b>Elem. Lewis</b>: Charlton T. Lewis, An Elementary " +
    "<i>Latin Dictionary</i><br/>");
  footer.append("<b>Lewis & Short</b>: Charlton T. Lewis, Charles Short, " +
    "<i>A Latin Dictionary</i><br/>");

  // Build scaffold
  modal_body.html("");
  modal_body.append(grammar);
  modal_body.append('<hr/>');
  modal_body.append(definition);
  modal_body.append(footer);

  // Launch search
  dictionary_search_grammar(dict_id, comp, modal_body);
}

function dictionary_search_grammar(dict_id, comp, modal_body) {
  var select = "[data-behavior='dictionary'][data-id='" + dict_id + "']";
  var part = dictionary_word(
    $(select + " #name_etymology_" + comp + "_particle").val()
  );
  var title = '<h2>Grammatical analyses</h2>';
  if (!part) {
    var message = "Only single words can be looked up";
    modal_body.children('.analyses').html(title)
      .append(dictionary_error_html(message));
    modal_body.children('.definition').html('<h2>Definition</h2>')
      .append(dictionary_error_html(message));
    return;
  }

  // Grammatical options (analysis)
  $.ajax({
    url: proxy + "xmlmorph",
    data: { lang: 'la', lookup: part },
    dataType: 'text'
  }).done(function(text) {
    var data = $.parseXML(text);
    var list = $('<ul></ul>');
    var lemmata = [];
    var texts = [];
    var help = $('<p>Click on a lemma (words in parenthesis) to see its ' +
                 'definition, or click "use" to copy the grammar to the ' +
                 'appropriate box in the etymology table</p>');
    help.addClass("text-muted small border-left px-2 mx-2");

    if ($(data).find("analyses analysis").length == 0) {
      help = '';
      list = $('<span class="text-danger ml-4">Term not found</span>');
    } else {
      $(data).find("analyses analysis").each(function() {
        // Parse analysis
        var analysis = $(this);
        var text = "";
        var lemma = analysis.children("lemma").text()
        if (!lemmata.includes(lemma)) lemmata.push(lemma);
        [
          "pos" , "number", "gender", "case", "dialect", "feature"
        ].forEach(function(i) {
          var val = analysis.children(i).text();
          if (!val | val == "sg") return;
          if (i == "case" & val != "gen") return;
          if (i == "pos" & val == "noun") val = "n";
          text = text + " " + val;
          if (i != "dialect" & val != "verb") text = text + ".";
        });
        texts.push(text);
        var item = $("<li></li>");
        var lemma_anchor = $('<a href="#"></a>').attr("data-lemma", lemma);
        lemma_anchor.append('<i class="far fa-bookmark small"> </i> ');
        lemma_anchor.append(document.createTextNode(lemma));
        lemma_anchor.on("click", function() {
          dictionary_search_definition(dict_id, comp, modal_body, lemma, 1);
          return false;
        });
        var anchor = $("<button type=button class='badge badge-pill " +
                       "badge-primary border-0 ml-2'>use</button>");
        anchor.on("click", function() {
          var target = $(select + " #name_etymology_" + comp + "_grammar");
          target.val(text);
          flash_modal(dict_id, target);
        });

        // Build item and add to list
        // Content from Perseus is always added as text
        item.append($("<b></b>").text(analysis.children("form").text()));
        item.append(document.createTextNode(text));
        item.append(" (");
        item.append(lemma_anchor);
        item.append(")");
        item.append(anchor);
        list.append(item);
      });
    }
    modal_body.children('.analyses').html('<h2>Grammatical analyses</h2>');
    modal_body.children('.analyses').append(help);
    modal_body.children('.analyses').append(list);
    if (!lemmata.includes(part)) lemmata.push(part);
    dictionary_search_definition(dict_id, comp, modal_body, lemmata[0], 1);
  }).fail(function(xhr) {
    // Report the failure, and look up the definition of the word itself
    modal_body.children('.analyses').html(title)
      .append(dictionary_error_html(dictionary_error(xhr)));
    dictionary_search_definition(dict_id, comp, modal_body, part, 1);
  });
}

function dictionary_search_definition(dict_id, comp, modal_body, part, src) {
  var select = "[data-behavior='dictionary'][data-id='" + dict_id + "']";
  var dicts = ['Perseus:text:1999.04.0059', 'Perseus:text:1999.04.0060'];
  var source_names = ['Lewis & Short', 'Elem. Lewis'];

  // Report process
  var spinner = '<i class="fas fa-spinner fa-spin mr-1 ml-2"> <i>';
  var cont = modal_body.children('.definition');
  cont.append(spinner);
  // The term may be a lemma from Perseus, so it's always text, and it's
  // compared to the lemmata rather than placed in a selector
  cont.append(document.createTextNode("Looking up " + part + "..."));
  var bold = "font-weight-bold";
  modal_body.find('.analyses a[data-lemma]').each(function() {
    var current = $(this).attr("data-lemma") === part;
    $(this).toggleClass(bold, current);
    $(this).find('i').toggleClass('fas', current).toggleClass('far', !current);
  });
  var title = $('<h2 class="input-group">Definition in</h2>');
  var title_src = $(
    '<select class="custom-select ml-2" id="dictionary-title-src"></select>'
  );
  for (var i = 0; i < dicts.length; i++) {
    var title_opt = $(
      '<option value="' + i + '">' + source_names[i] + '</option>'
    );
    if (i == src) title_opt.attr("selected", true);
    title_src.append(title_opt);
  }
  title_src.on("change", function() {
    var new_src = $(this).prop("selectedIndex");
    dictionary_search_definition(dict_id, comp, modal_body, part, new_src)
  });
  title.append(title_src);
  title.append(
    '<div class="input-group-append">' +
      '<label for="dictionary-title-src" class="input-group-text">' +
      '<i class="fas fa-exchange-alt"> </i></label></div>'
  );
  var help = $('<p>Click on "use" to copy the definition to the appropriate ' +
               'box in the etymology table, or see the full formatted ' +
               'definition for the term below in the grey box</p>');
  help.addClass("text-muted small border-left px-2 mx-2");

  // Definition
  $.ajax({
    url: proxy + "loadquery",
    data: { doc: dicts[src] + ':entry=' + part },
    dataType: 'text'
  }).done(function(data) {
    // Fix result for embedding: parseHTML drops scripts, but not other
    // active content or inline event handlers, so remove those too
    var result = $('<div></div>').append($.parseHTML(data));
    result.find(
      "script, style, iframe, frame, object, embed, form, base, link, meta"
    ).remove();
    result.find("*").each(function() {
      var element = this;
      Array.from(element.attributes).forEach(function(attr) {
        if (/^on/i.test(attr.name)) element.removeAttribute(attr.name);
      });
    });
    result.find("a").each(function() {
      var href = $(this).attr("href");
      $(this).attr("href", perseus + href);
    });

    // Parse definitions
    var cont = modal_body.children('.definition');
    cont.html(title);
    cont.append(help);
    var list = $('<ul class="mb-3"></ul>');
    result.find("div.lex_sense > i").each(function() {
      var description = $(this).text();
      if (/[0-9]|^([a-z ]*\.)*$/i.test(description)) return;
      var item = $("<li></li>");
      var anchor = $("<button type=button class='badge badge-pill " +
                     "badge-primary border-0 ml-2'>use</button>");
      anchor.on("click", function() {
        var target = $(select + " #name_etymology_" + comp + "_description");
        target.val(description);
        flash_modal(dict_id, target);
      });
      item.append(document.createTextNode(description));
      item.append(anchor);
      list.append(item);
    });
    cont.append(list);

    // Show raw definition
    var def = $(
      '<div class="raw-entry mx-2 p-2 border bg-light mb-2"></div>'
    );
    def.append(result);
    cont.append(def);
  }).fail(function(xhr) {
    var cont = modal_body.children('.definition')
    cont.html(title);
    cont.append(dictionary_error_html(dictionary_error(xhr)));
  });
}

function dictionary_search_button(dict_id, comp) {
  var select = "[data-behavior='dictionary'][data-id='" + dict_id + "']";
  var td = $(select + " #name_etymology_" + comp + "_dict");
  td.html('');
  var latin = [
    "L", "L.", "Latin", "N.L.", "NL", "NL.", "Neolatin", "Neo Latin",
    "Neo-Latin",
    // The dictionary includes Greek entries
    "Greek", "Gr.",
    // We might as well try if the language is blank
    ""
  ];
  var lang = $(select + " #name_etymology_" + comp + "_lang").val();
  if (!latin.includes(lang)) return;

  if (comp == "xx") {
    var part_id = select + " #name_etymology_xx_particle";
    $(part_id).val($(part_id).text());
  }
  var part = $(select + " #name_etymology_" + comp + "_particle").val();
  if (!part) return;

  var button = $('<button type=button data-toggle=modal' +
    ' data-target="#' + dict_id + '" class="btn btn-sm btn-info"' +
    ' title="Look up in the dictionary"' +
    ' aria-label="Look up in the dictionary">' +
    '<i class="fas fa-book" aria-hidden="true"> </i></button>');
  button.on("click", function() { dictionary_search(dict_id, comp); })
  td.html(button);
}

$(document).on("turbolinks:load", function() {
  const components = ["p1", "p2", "p3", "p4", "p5", "xx"];
  const fields     = ["lang", "particle"];
  $("[data-behavior='dictionary']").each(function() {
    console.log('Initializing Dictionary Lookup');
    var dict_id = $(this).data("id");
    var select  = "[data-behavior='dictionary'][data-id='" + dict_id + "']";
    components.forEach(function(comp_i) {
      fields.forEach(function(field_i) {
        var id = "name_etymology_" + comp_i + "_" + field_i;
        $(select + " #" + id).on("change", function() {
          dictionary_search_button(dict_id, comp_i);
        });
      });
      dictionary_search_button(dict_id, comp_i);
    });
  });
});

