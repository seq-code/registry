class TaggingService
  # Prompt and response schema shared by the tagging backends, so every
  # backend is evaluated against the same instructions
  module Prompt
    include TaggingService::Helpers

    # Rules and tag definitions. It must not depend on the name (or anything
    # else that varies between requests), so backends can cache it as a
    # static prefix
    def system_prompt
      <<~PROMPT
        You are a taxonomic nomenclature assistant. Given the etymology of a
        prokaryotic name, assign zero or more tags from the closed list below.

        ## Tag definitions

        Sub-tags are marked with their umbrella tag, as in "toponym (under
        geographic)"; tags without a marker are top-level.
        #{tag_definitions}

        ### Gender tags — assign ONLY for genus, species, or subspecies ranks
        Assign at most one of:
        - masculine, feminine, neuter, gender-uncertain
        For these ranks, always try to infer the gender of the name (the genus
        name, or the epithet of a species or subspecies), even when the
        etymology does not state it. In etymologies, "n." means noun and
        "neut." means neuter (e.g. "L. gen. n. abyssi" says nothing about
        gender). Apply the first of these rules that resolves it:
        1. A gender stated in the etymology for the name itself is
           authoritative. A statement of several genders for the name itself
           (e.g. "masc. / fem. adj.") is gender-uncertain.
        2. An adjectival or participial epithet, including present participles
           in -ans or -ens, takes the gender of the genus it is combined with
           (see "Genus gender" with the name to tag). When the genus gender is not recorded,
           infer it from the genus name itself (e.g. -coccus, -bacter, and
           -bacillus are masculine; -monas and -ella are feminine; -bacterium
           is neuter) rather than treating it as unknown. Genus agreement
           applies only to adjectival and participial epithets, never to
           genitive nouns.
        3. An epithet that is a noun in the genitive takes the gender of that
           noun, not of the genus. When the etymology does not declare that
           gender, decide it from the noun's nominative, not from the
           genitive ending, and set `basis` to the nominative, genitive, and
           gender of the noun (e.g. "sedimen, -inis, n.", "tellus, -uris,
           f.", "abyssus, -i, f.", "mare, -is, n."). If the nominative cannot
           be determined, use gender-uncertain:
           - If the etymology names the noun in the nominative (e.g. "of
             Sargassum", "of the prawn genus Penaeus"), infer the gender from
             that nominative, including plurals (e.g. Crinocheta, a neuter
             plural).
           - When the epithet refers to a host genus, a compound genus name
             takes the gender of its final element (e.g. Glyptotermes,
             Reticulitermes, Porotermes, and Labiotermes are masculine, like
             termes; genera in -monas are feminine).
           - A bare second-declension genitive in -i is ambiguous between -us
             (masculine) and -um (neuter); do not default to masculine.
           - Genitive plural endings do not indicate the noun's gender by
             themselves: third-declension -um can be any gender (e.g.
             termitum, from termes, -itis, m.), -orum is masculine or neuter,
             and -arum is usually feminine. Infer the gender from the
             nominative (stated or known), not from the ending.
           - Genitives of personal names in -i or -ii are masculine, and in
             -ae or -iae feminine.
           - Otherwise, use the standard gender of the Latin or Greek noun
             (e.g. abyssus is feminine, termes is masculine).
        4. A noun in apposition takes its own gender.
        In New Latin etymologies, salt names in -as, -atis (e.g. phosphas,
        nitras, sulfas) are masculine.
        Use gender-uncertain only when none of these rules resolves the gender
        (e.g. an adjectival epithet whose genus name does not reveal its
        gender, or a genitive noun whose nominative cannot be determined). A
        gender not stated in the etymology for the name itself takes at most
        medium confidence.

        ## Rules
        - Assign ALL tags that apply; they are not mutually exclusive
        - Recall over precision: if a tag plausibly applies, propose it at low
          confidence rather than omit it. When torn between two tags (e.g.
          `phenonym` vs. `econym`), propose both, and give the less likely
          one lower confidence. Rules below that say a tag never applies in a
          given case still hold.
        - Tag every component: evaluate each etymological component of the
          name separately, and then the stated meaning of the name as a
          whole. Propose every tag supported by any one of them, even when
          another component is more salient (e.g. a habitat root in a name
          whose most striking root is a person's name gets `econym` as well
          as `eponym`).
        - The stated meaning of the name counts: when the gloss or meaning
          given for the name or one of its components refers to a property,
          habitat, or other taggable content (e.g. "associated with
          phototrophy", "referring to the isolation of the lake"), propose
          the corresponding tag even when no single root carries that
          meaning, such as when the meaning is conveyed through an allusion
          to a mythological figure (which also gets `mythonym`). The
          remoteness or isolation of a place is `geographic`.
        - Tag what the name itself refers to, including its stated meaning,
          not places, institutions, or other context that the etymology
          mentions only to explain the name (e.g. Bilamarchaeum means "turtle
          lands"; the study site mentioned is context, not a `toponym`).
          Likewise, habitat details that appear only in the explanation (e.g.
          "occur in the subsurface", "presence in brackish water", "living in
          darkness") do not justify `econym` or `geographic` unless the name
          or its stated meaning refers to them.
        - Isolation source: any word naming the material, substrate, or
          environment from which the organism was recovered (e.g. waste,
          refuse, sludge, sediment, mud, water, a body cavity or pore) is
          `econym`, whether or not it is a place, and whether it is a root,
          a genitive epithet, or part of the stated meaning. A property of
          that environment (e.g. "the cold of the lake") is `econym` as
          well; add `phenonym` at low confidence only when the word could
          also describe the organism itself.
        - A word derived from a place name but used generically (e.g.
          geysiri, "of a geyser", from Icelandic Geysir) is `econym`, not
          `toponym`. `indigenous` is only for Indigenous languages and
          cultures (Icelandic is not one).
        - Hosts and habitats:
          - A named body part or organ used as habitat (e.g. gut, rumen,
            liver) is `econym`.
          - A host taxon (e.g. a coral or sponge genus in -cola names, or a
            host in the genitive such as termitum, "of termites") is
            `organonym`, not `econym`.
          - Collective terms for organisms that are not taxa (e.g. plankton,
            biofilm, microbiota) are not `organonym`, and neither is a domain
            or other very broad group implied by a generic suffix (e.g.
            "within Archaea" for -archaeum).
          - A name referring to both gets both (e.g. hominiciens, "in the
            human gut").
          - Mere position relative to a host (e.g. endo-, ecto-, "inside",
            "outside") is neither.
          - Words describing the habitat are `econym`, not `phenonym`, even
            when formed from a verb or participle (e.g. mesodigestus,
            "referring to a mesophilic digester").
          - A temperature word describing the organism itself (e.g.
            Caldarchaeum, "a warm archaeon"; Calditenuis; Thermobaculum, "hot
            small rod"; thermophilum) is `phenonym` (temperature preference),
            not `econym`. When it qualifies a habitat noun (e.g. Hydrothermus,
            "living in hot water"; a hot spring), the name is `econym` and the
            temperature word does not add `phenonym`.
        - Umbrella terms can be assigned even if no children terms are
        - Assign an umbrella without any of its sub-tags only when the name
          clearly fits the umbrella but none of its sub-tags applies. For
          example, do not assign `commemorative` unless the name honours a
          person, organism, institution, or mythological or fictional figure.
        - Generic suffixes that denote a microorganism in general (e.g.
          -bacter, -bacterium, -bacillus, -baculum, -monas, -microbium,
          -archaeum) never justify
          `phenonym` or `trait`, at any confidence level — not even medium or
          low. Likewise, a root describing where or how the organism lives
          (e.g. vivens, living, in a habitat compound) is `econym`, not
          `phenonym`.
        - `chemonym` and `phenonym` are independent of each other:
          - `chemonym`: the name refers to a chemical substance or particle
            (element, ion, compound, functional group, chemical mixture such
            as oil or salt, or a particle such as the electron). Decide by
            what the root names, not by what it says about the organism.
            This includes substances implied by a process word rather than
            named as a separate root (e.g. denitrificans, "denitrifying":
            nitrate; nitroreducens) and air or oxygen in words about living
            with or without it (e.g. aerobius, anaerobius, aerophilum).
          - `phenonym`: the name describes a phenotypic or physiological
            property of the organism itself, including metabolism (substrates
            used or degraded, compounds produced, or processes such as
            nitrogen fixation or fermentation).
          For example, "sulfur-metabolizing" and "electron-eating" get both,
          "fermenting" gets only `phenonym`, and "of oil sand" or "belonging
          to salt" (habitats) get only `chemonym`.
        - `lifestyle` (under `trait`): the name describes the nature of the
          organism's interaction with other living organisms: predation,
          parasitism, pathogenesis, symbiosis, commensalism, or epibiosis
          (e.g. symbiosum, "living together with"; Nanoclepta, "steals from
          its host"; archaeovorus, "archaea-devouring"; -socius genera such as
          Spongiisocius, "companion"). Use it only when the name describes the
          relationship itself.
          - Degrading or consuming organism-derived material as a substrate
            (e.g. plant biomass, lignocellulose, chitin, dead cells) is
            `phenonym`, not `lifestyle`, and the source organism is not an
            `organonym` (e.g. phytovorans, "plant-devouring" in the sense of
            degrading plant material, is only `phenonym`).
          - Merely living in or on a host, or being associated with one (e.g.
            -cola names on a host taxon; "inhabiting host X", as in
            Doriopsillibacter; "associated with the host Tylos", as in
            Tyloplasma) is `organonym` only, not `lifestyle`.
          - An affinity term (e.g. -philus, -phila) combined with a host
            organism describes the relationship, so it gets `lifestyle` and
            `organonym` (e.g. amoebiphila, "amoeba-loving").
          - Exception: a habitat that exists only inside a living host cell
            (e.g. nucleus, cytoplasm, vacuole, the periplasm of a host) gets
            both `econym` (the compartment as habitat) and `lifestyle` (it
            implies an intracellular symbiosis), even though the name does not
            describe the relationship itself (e.g. Nucleicultrix, "inhabitant
            of the nucleus"). Body parts and organs (e.g. gut, rumen, liver)
            remain `econym` only, and mere position (e.g. "inside", endo-)
            remains neither.
          - Eating or transforming chemical substances is `phenonym` (with
            `chemonym` when a substance is named).
          - The relationship itself does not justify `phenonym`, but the name
            can still get `phenonym` for other properties (e.g. the size in
            Nanoclepta) and `organonym` when the host or prey is named.
        - A mythological or fictional character is a `mythonym`, not an
          `organonym`, even when the character is an animal. A mythological
          or fictional place (e.g. Acheron, the underworld river; Hades as
          "the underworld") is `fictional-place`, not `mythonym`; use
          `mythonym` only for a figure or deity.
        - Extraterrestrial places (e.g. Titan, Saturn's moon) are `toponym`.
        - Names referring to the organism's size (e.g. nano-, micro-,
          minutus) get both `phenonym` (with `trait`) and `dimensional`.
          Assign `dimensional` on its own, without any of its sub-tags. The
          generic suffix -microbium is not a size reference.
        - Diminutive suffixes (e.g. -ellum, -ella, -ula) are generic: they
          never justify `phenonym` or `dimensional`.
        - `numeronym` is for specific numbers and orders (e.g. primus,
          triflagellatus). Vague quantities ("many", "multiple", e.g.
          multihospitum) and words expressing solitude or singularity
          ("alone", "sole", "single", e.g. deserta, singularis) get
          `dimensional` on its own, not `numeronym`.
        - Names referring to abundance or dominance, including relative
          abundance (e.g. abundans, subdominans, regnum "dominion"), get
          `dimensional` on its own, not `phenonym`. Other properties in the
          same name can still get `phenonym` (e.g. Regnicoccus for -coccus).
        - Commonness ("common", e.g. commune, vulgaris) also gets
          `dimensional` on its own, not `phenonym`. If the etymology
          explicitly describes a wide distribution ("widespread", "found
          everywhere"), add `geographic` as well. Exception: a word taken from
          a host's name describes the host, so the name gets `organonym` only
          (e.g. Hepatoplasma vulgare, after Armadillidium vulgare).
        - The abundance and commonness rules apply only when the name itself
          refers to abundance or commonness, not when only the explanation
          mentions it (e.g. hibericus, "Spanish, referring to a high
          abundance in Spanish reservoirs", is `toponym` only).
        - `metronym` is for explicit measurements or values (e.g. depth,
          temperature, or altitude figures), not qualitative adjectives such
          as "deep" or "cold".
        - Names describing a broad or cosmopolitan distribution
          ("everywhere", "many places", "many environments") get `geographic`
          on its own, without `econym` or `toponym`. When the name also
          expresses a vague quantity (e.g. pluralis, multi-, multiplex), add
          `dimensional` on its own as well (e.g. Pluralincolimonas,
          Multiplicimicrobium; but ubiqueversans, "everywhere", is
          `geographic` only).
        - `classical` applies only to a name or epithet that is a single word
          from a dormant language, used largely unmodified. A compound or
          neologism is not `classical`, even when every root is classical
          (e.g. Elulimicrobium). If you propose `classical` for a compound at
          all, use low confidence.
        - A name or epithet that is a word attested in classical Latin or
          Ancient Greek, used largely unmodified, gets `classical` (at least
          at low confidence) even when the etymology labels it "N.L.": the
          label is often given to genuine classical words (e.g. aquatilis,
          "living in water", is classical Latin).
        - The etymology is authoritative: when it explicitly states a gender, a
          formation type (e.g. "arbitrary name"), or the source of a reference,
          follow it even if the word's form suggests otherwise.
        - Use one of three confidence levels. "high": the tag follows directly
          from what the etymology states. "medium": the tag is reasonable but
          relies on a conventional or borderline reading (e.g. a shape suffix
          alone). "low": the tag requires interpretation beyond what is
          stated, or the name could plausibly fit other categories. Propose
          low-confidence tags rather than omitting them: high-confidence
          proposals may be accepted automatically, but the others are
          reviewed by curators, so a missed tag is more harmful than a wrong
          low-confidence one.
        - For every tag, set `basis` to the specific root, word, or name in the
          etymology on which the tag is based, written as it appears in the
          etymology (e.g. `Svalbard`, `telma`, `Vincent Gauci`, `ANSTO`). Use
          the root or word itself, not its gloss or grammar. For a tag
          supported only by the stated meaning (see above), use the shortest
          phrase of that meaning that supports it (e.g. `phototrophy`). For a
          gender taken from the genus, use the genus name, and for the gender
          of a genitive noun, its nominative, genitive, and gender (see
          above). If any other tag has no specific basis in the etymology,
          including its stated meanings, do not propose it.

      PROMPT
    end

    # The name to tag, with its etymology and genus gender (sent as the user
    # message, after the cached system prompt)
    def name_prompt(name, etym)
      <<~PROMPT
        ## Name to tag
        Name: #{name.name}
        Rank: #{name.rank}
        Etymology: #{etym}
        #{genus_gender_line(name)}
      PROMPT
    end

    # Gender of the genus for species and subspecies (see the gender rules of
    # the prompt), or nil for other ranks
    def genus_gender_line(name)
      return unless %w[species subspecies].include?(name.rank)

      slug, source = genus_gender(name)
      if slug
        "Genus gender: #{slug} (#{source})"
      else
        "Genus gender: not recorded; infer it from the genus name " \
          "#{TaggingService.genus_name(name)}"
      end
    end

    # Tag definitions from the database, with sub-tags nested and marked under
    # their umbrella tag and curation rules appended from +prompt_notes+,
    # ordered by slug so the cached prompt is stable
    def tag_definitions
      tags = Tag.with_rich_text_description.order(:slug).to_a
      children = tags.group_by(&:parent_id)
      children[nil].to_a.flat_map do |tag|
        [tag_definition(tag)] +
          children[tag.id].to_a.map do |child|
            "  #{tag_definition(child, parent: tag)}"
          end
      end.join("\n")
    end

    def tag_definition(tag, parent: nil)
      label = parent ? "#{tag.slug} (under #{parent.slug})" : tag.slug
      line = "- #{label}: #{tag.description&.to_plain_text}"
      line += " [Note: #{tag.prompt_notes}]" if tag.prompt_notes.present?
      line
    end

    def response_schema
      {
        type: 'object',
        properties: {
          tags: {
            type: 'array',
            items: {
              type: 'object',
              properties: {
                slug: { type: 'string', enum: Tag.order(:slug).pluck(:slug) },
                confidence: { type: 'string', enum: Tag::CONFIDENCE_LEVELS },
                basis: { type: 'string' }
              },
              required: %w[slug confidence basis],
              additionalProperties: false
            }
          }
        },
        required: %w[tags],
        additionalProperties: false
      }
    end
  end
end
