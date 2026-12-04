class TaggingService
  class Error < StandardError
  end

  # Returns Array of { 'slug' => String, 'confidence' => one of
  # Tag::CONFIDENCE_LEVELS }, expanded with implied tags (which also carry
  # 'implied_by' => [slugs]); see Tag.expand. Proposals based only on one of
  # their tag's excluded bases are dropped before expansion, so they don't
  # imply other tags either. Gender and classical tags are then decided from
  # the name's own etymology whenever it settles them; see assign_gender and
  # assign_classical
  # Raises TaggingService::Error on unrecoverable failure
  def self.propose(name)
    proposals = drop_excluded_bases(backend.new.propose(name))
    proposals = cap_unstated_formation(name, proposals)
    proposals = drop_foreign_bases(name, proposals)
    proposals = assign_vernacular(name, proposals)
    proposals = assign_arbitrary(name, proposals)
    Tag.expand(assign_classical(name, assign_gender(name, proposals)))
  end

  # Token usage fields reported by the backend, totalled across requests
  USAGE_FIELDS = %w[
    input_tokens cache_creation_input_tokens cache_read_input_tokens
    output_tokens
  ].freeze

  # Totals of USAGE_FIELDS (and 'requests') since the last reset_usage
  def self.usage
    @usage ||= reset_usage
  end

  def self.reset_usage
    @usage = (['requests'] + USAGE_FIELDS).index_with(0)
  end

  # Add the +usage+ of a backend response (a Hash with String keys) to the
  # totals, and log it at debug level
  def self.record_usage(usage)
    return if usage.blank?

    Rails.logger.debug("TaggingService usage: #{usage.slice(*USAGE_FIELDS)}")
    self.usage['requests'] += 1
    USAGE_FIELDS.each { |field| self.usage[field] += usage[field].to_i }
  end

  # One line with the usage totals, for the tagging tasks
  def self.usage_summary
    "Token usage over #{usage['requests']} requests: " +
      USAGE_FIELDS.map { |field| "#{field} #{usage[field]}" }.join(', ')
  end

  # Gender tag slugs and the Name predicate declaring each gender
  GENDER_PREDICATES = {
    'masculine' => :masculine?,
    'feminine' => :feminine?,
    'neuter' => :neuter?
  }.freeze

  # Words in an etymology that state how a name was constructed
  FORMATION_TERMS =
    /arbitrar|anagram|acronym|abbreviat|initials|letters|portmanteau/i

  # Cap direct `formed` and `arbitrary` proposals at low confidence (with
  # 'capped' => true) unless the etymology of +name+ says how the name was
  # constructed: models tend to propose them for ordinary compounds, with the
  # whole name as basis. Acronyms imply `formed` through Tag.expand, which
  # runs later, so they are unaffected
  def self.cap_unstated_formation(name, proposals)
    return proposals if name.full_etymology(false).to_s.match?(FORMATION_TERMS)

    proposals.map do |proposal|
      next proposal unless %w[formed arbitrary].include?(proposal['slug']) &&
                           proposal['confidence'] != 'low'

      proposal.merge('confidence' => 'low', 'capped' => true)
    end
  end

  # Drop proposals for a species or subspecies whose basis does not occur
  # in the name's own etymology, which only covers the epithet: models
  # sometimes tag the genus name instead (e.g. `lifestyle` with basis
  # Poriferisocius for Poriferisocius aerobius), or a truncated root. Gender
  # proposals are exempt, as their basis can legitimately be the genus or a
  # nominative absent from the etymology. Words are compared without case or
  # diacritics, ignoring those shorter than three letters; a proposal is
  # kept if any word of its basis occurs in the etymology
  def self.drop_foreign_bases(name, proposals)
    return proposals unless %w[species subspecies].include?(name.rank)

    etymology = fold_text(name.full_etymology(false))
    return proposals if etymology.blank?

    proposals.reject do |proposal|
      next false if Tag::GENDER_SLUGS.include?(proposal['slug'])

      words = basis_words(proposal['basis'])
      words.any? && words.none? { |w| etymology.include?(w) }
    end
  end

  # Words of +basis+ of at least three letters, folded (see fold_text) and
  # without hyphens or trailing dots (e.g. "Sulfurit-" -> "sulfurit")
  def self.basis_words(basis)
    fold_text(basis).split(%r{[\s,;/()'"]+})
                    .map { |w| w.gsub(/\A-+|[-.]+\z/, '') }
                    .select { |w| w.length >= 3 }
  end

  def self.fold_text(text)
    I18n.transliterate(text.to_s, replacement: '').downcase
  end

  # Statements that a name was formed arbitrarily, e.g. "arbitrary name",
  # "an arbitrarily formed name", "name formed arbitrarily", "arbitrarily
  # coined", "an arbitrary combination of letters"
  ARBITRARY_STATEMENT = /
    \barbitrar(?:y|ily)\s+(?:(?:formed|coined|constructed|chosen)\s+)?
      (?:name|word|epithet|combination|formed|coined|constructed|chosen)\b
    | \b(?:formed|coined|constructed|chosen)\s+arbitrarily\b
  /ix

  # Propose `arbitrary` at high confidence when the etymology states that
  # the name was formed arbitrarily: models often give only `formed` (e.g.
  # audaxviator, "arbitrary name, courageous traveler")
  def self.assign_arbitrary(name, proposals)
    return proposals unless name.full_etymology(false).to_s.match?(ARBITRARY_STATEMENT)

    proposals.reject { |p| p['slug'] == 'arbitrary' } +
      declared_proposal('arbitrary', 'stated in etymology')
  end

  # Languages named in etymologies that are not vernacular: classical
  # and other dormant languages (see the `classical` and `vernacular` tags).
  # A bare "Greek" or "Latin" means the classical language by convention;
  # languages that are also living (e.g. Hebrew, Arabic) are dormant only
  # with a qualifier (see DORMANT_QUALIFIERS)
  DORMANT_LANGUAGES = %w[
    Latin Greek Akkadian Sanskrit Sumerian Hittite Egyptian Coptic
    Aramaic Avestan Gothic Phoenician Pali Prakrit Syriac Etruscan Norse
    Babylonian Elamite Ugaritic Hurrian Luwian Tocharian Sogdian Pahlavi
    Punic Oscan
  ].freeze

  # Qualifiers marking a historical stage of a language (e.g. "classical
  # Arabic", "Biblical Hebrew", "Old Norse"), compared after fold_text
  DORMANT_QUALIFIERS = %w[
    old ancient classical biblical middle archaic medieval vedic koine new
  ].freeze

  # "in the <Language> language", optionally with one qualifier word before
  # the language (e.g. "in the classical Arabic language", "from the
  # Mexican Purepecha language")
  LANGUAGE_MENTION = /
    \b(?:in|from)\s+(?:(?:the|a|an)\s+)?
    (?:([[:alpha:]-]+)\s+)?([[:upper:]][[:alpha:]'-]+)\s+language\b
  /x

  # Propose `vernacular` (medium confidence) when the etymology names a word
  # "in the <Language> language" (e.g. "buru, meaning kangaroo in the
  # Dharawal language"), unless the language is dormant or the model
  # already proposed it. Models often miss these despite the prompt notes
  def self.assign_vernacular(name, proposals)
    return proposals if proposals.any? { |p| p['slug'] == 'vernacular' }

    qualifier, language = name.full_etymology(false).to_s.match(LANGUAGE_MENTION)&.captures
    return proposals if language.nil? || dormant_language?(qualifier, language)

    basis = [qualifier, language, 'language'].compact.join(' ')
    proposals + declared_proposal('vernacular', basis, 'medium')
  end

  # Whether +language+, preceded by +qualifier+ (or nil), names a dormant
  # language. Hyphenated names are judged by their last part (e.g.
  # Neo-Latin), and "Modern" overrides the list (e.g. Modern Greek)
  def self.dormant_language?(qualifier, language)
    qualifier = fold_text(qualifier)
    return true if DORMANT_QUALIFIERS.include?(qualifier)
    return false if qualifier == 'modern'

    DORMANT_LANGUAGES.include?(language.split('-').last)
  end

  def self.drop_excluded_bases(proposals)
    excluded =
      Tag.where.not(excluded_bases: [nil, ''])
         .to_h { |tag| [tag.slug, tag.excluded_bases_list] }
    proposals.reject do |proposal|
      excluded.fetch(proposal['slug'], [])
              .include?(Tag.normalize_basis(proposal['basis']))
    end
  end

  # Replace the gender proposals with the gender declared in the grammar of
  # +name+ itself, proposed at high confidence, or gender-uncertain if
  # several genders are declared (e.g. "masc. / fem. adj."). Otherwise, the
  # model's gender proposals are kept but capped at medium confidence
  # (carrying 'capped' => true), and reduced to one (see single_gender).
  # Ranks without grammatical gender get no gender tags at all
  def self.assign_gender(name, proposals)
    others = proposals.reject { |p| Tag::GENDER_SLUGS.include?(p['slug']) }
    return others unless Helpers::GENDER_RANKS.include?(name.rank)

    declared = declared_genders(name)
    if declared.size == 1
      return others +
             declared_proposal(declared.first, 'declared in etymology')
    elsif declared.size > 1
      return others + declared_proposal(
        'gender-uncertain', 'declared in etymology (multiple genders)'
      )
    end

    capped = proposals.map do |proposal|
      next proposal unless Tag::GENDER_SLUGS.include?(proposal['slug']) &&
                           proposal['confidence'] == 'high'

      proposal.merge('confidence' => 'medium', 'capped' => true)
    end
    single_gender(
      check_gender_basis(name, capped) + eponym_gender(name, proposals)
    )
  end

  # Gender of a species or subspecies epithet that is the genitive of a
  # personal name, as nomenclature rules derive it from the ending: -i or -ii
  # is masculine, and -ae or -iae feminine. Proposed at medium confidence,
  # like other genders not stated in the etymology, and only when the model
  # proposed `eponym`, as a bare genitive in -i is otherwise ambiguous
  # between -us and -um nouns (e.g. abyssi). Other endings (e.g. -orum,
  # -arum, for several people) are left to the model
  def self.eponym_gender(name, proposals)
    return [] unless proposals.any? { |p| p['slug'] == 'eponym' } &&
                     epithet_grammar?(name, /gen(\.|itive)/)

    epithet = name.last_epithet.to_s.downcase
    slug, ending =
      if (ending = epithet[/i?ae\z/]) then ['feminine', ending]
      elsif (ending = epithet[/ii?\z/]) then ['masculine', ending]
      end
    return [] unless slug

    declared_proposal(
      slug, "genitive of personal name (-#{ending})", 'medium'
    )
  end

  # Gender markers ending the basis of the gender of a genitive noun (e.g.
  # "sedimen, -inis, n."), mapped to their tags
  GENDER_MARKERS = {
    'm' => 'masculine', 'masc' => 'masculine',
    'f' => 'feminine', 'fem' => 'feminine',
    'n' => 'neuter', 'neut' => 'neuter'
  }.freeze

  # Make the gender proposals consistent with their basis. A basis ending
  # with a gender marker (e.g. "sedimen, -inis, n.") decides the gender, or
  # gives gender-uncertain at low confidence if it has several markers (e.g.
  # "m./f."), unless the epithet is adjectival or participial: those take
  # the gender of the genus, not of a root in the basis (e.g. ruminiciens,
  # "rumen, -inis, n."). A basis that is the genus name means genus
  # agreement, so the proposal is dropped if the epithet is a genitive
  # noun, to which genus agreement never applies
  def self.check_gender_basis(name, proposals)
    genitive = epithet_grammar?(name, /gen(\.|itive)/)
    adjectival = epithet_grammar?(name, /(adj|part)(\.|ective|iciple)/)
    candidatus = /\ACandidatus /
    genus = genus_name(name).to_s.sub(candidatus, '')
    proposals.filter_map do |proposal|
      next proposal unless Tag::GENDER_SLUGS.include?(proposal['slug'])

      basis = proposal['basis'].to_s.strip
      next if genitive && basis.sub(candidatus, '').casecmp?(genus)

      marked = adjectival ? [] : marked_genders(basis)
      case marked.size
      when 0 then proposal
      when 1 then proposal.merge('slug' => marked.first)
      else
        proposal.merge('slug' => 'gender-uncertain', 'confidence' => 'low')
      end
    end
  end

  # Gender tags of the last marker directly following a comma in +basis+
  # (e.g. ", f." or ", m./f."), ignoring parentheticals and any text after
  # it (e.g. "grumulus, -i, m. (genitive noun)"), or none
  def self.marked_genders(basis)
    marker = /(?:masc|fem|neut|m|f|n)\./i
    markers = basis.gsub(/\([^()]*\)/, '')
                   .scan(%r{,\s*(#{marker}(?:\s*(?:/|or|and)\s*#{marker})*)}i)
                   .last&.first
    return [] unless markers

    markers.scan(/(masc|fem|neut|m|f|n)\./i).flatten
           .map { |m| GENDER_MARKERS[m.downcase] }.uniq
  end

  # Whether the grammar of +name+ (a species or subspecies) has a term
  # matching +regex+, treating errors (and missing grammar) as false
  def self.epithet_grammar?(name, regex)
    return false unless %w[species subspecies].include?(name.rank)

    name.grammar_has?(regex) ? true : false
  rescue StandardError
    false
  end

  # Name of the genus of +name+, from its lineage or the name itself
  def self.genus_name(name)
    name.genus&.name || name.name.sub(/\ACandidatus /, '').split.first
  end

  # Keep only the gender proposal of highest confidence, as gender tags are
  # mutually exclusive. If several genders tie at that confidence, keep the
  # model's gender-uncertain proposal among them or, failing that, propose
  # gender-uncertain at low confidence, as the tie means the model is unsure
  # (or no gender, if that tag doesn't exist)
  def self.single_gender(proposals)
    genders, others =
      proposals.partition { |p| Tag::GENDER_SLUGS.include?(p['slug']) }
    return proposals if genders.map { |p| p['slug'] }.uniq.size < 2

    rank = ->(p) { Tag::CONFIDENCE_LEVELS.index(p['confidence']).to_i }
    top = genders.map(&rank).max
    tied = genders.select { |p| rank[p] == top }
    slugs = tied.map { |p| p['slug'] }.uniq
    return others + [tied.first] if slugs.size == 1

    uncertain = tied.find { |p| p['slug'] == 'gender-uncertain' }
    uncertain ||= {
      'slug' => 'gender-uncertain', 'confidence' => 'low',
      'basis' => "tie between #{slugs.join(' and ')}"
    }
    return others unless Tag.exists?(slug: 'gender-uncertain')

    others + [uncertain]
  end

  # Gender terms in grammar, however separated (e.g. "masc./fem.",
  # "masc., fem."), mapped to their tags
  GENDER_TERMS = {
    'masc' => 'masculine', 'fem' => 'feminine', 'neut' => 'neuter'
  }.freeze
  GENDER_TERM_PATTERN =
    /(?<![[:alpha:]])(masc|fem|neut)(?:\.|uline|inine|er)?(?![[:alpha:]])/i

  # Gender tag slugs declared in the grammar of +name+ itself, from the Name
  # predicates and from the gender terms found in the grammar, which the
  # predicates miss when they aren't separated by spaces
  def self.declared_genders(name)
    declared = GENDER_PREDICATES.select do |_slug, predicate|
      declares_gender?(name, predicate)
    end.keys
    terms =
      name.grammar.to_s.scan(GENDER_TERM_PATTERN).flatten
          .map { |term| GENDER_TERMS[term.downcase] }
    GENDER_PREDICATES.keys & (declared | terms)
  rescue StandardError
    declared || []
  end

  # Replace the classical proposals with one decided from the etymology if
  # it is a single Latin word identical to the name or epithet (see
  # classical_component and classical_confidence). Otherwise, the model's
  # proposals are dropped if the structured etymology has several
  # components, as a compound is never classical, and capped at medium
  # confidence (carrying 'capped' => true) if not, as the code can't yet
  # tell a transliteration from a form with an undeclared suffix
  def self.assign_classical(name, proposals)
    if (component = classical_component(name))
      word = name.etymology(component, :particle)
      return proposals.reject { |p| p['slug'] == 'classical' } +
             declared_proposal(
               'classical', "L. #{word}", classical_confidence(name, component)
             )
    end

    compound = !name.etymology_text? && etymology_components(name).size > 1
    proposals.filter_map do |proposal|
      next proposal unless proposal['slug'] == 'classical'
      next if compound
      next proposal unless proposal['confidence'] == 'high'

      proposal.merge('confidence' => 'medium', 'capped' => true)
    end
  end

  # The only component of the structured etymology of +name+, if its
  # language is "L." (not "N.L.") and its word is identical to the name or
  # epithet, ignoring case. Only genus, species, and subspecies names are
  # considered, as higher ranks carry rank suffixes. Greek words are left to
  # the model, as transliteration changes their form, and free-text
  # etymologies are not parsed
  def self.classical_component(name)
    return if name.etymology_text? ||
              !Helpers::GENDER_RANKS.include?(name.rank)

    components = etymology_components(name)
    return unless components.size == 1 &&
                  name.etymology(components.first, :lang) == 'L.'

    word = name.etymology(components.first, :particle)
    components.first if word.present? && word.casecmp?(name.last_epithet)
  end

  # Components of the structured etymology of +name+ with any field set,
  # ignoring the particle of :xx (always the name or epithet itself)
  def self.etymology_components(name)
    Name.etymology_particles.select do |component|
      Name.etymology_fields.any? do |field|
        next if component == :xx && field == :particle

        name.etymology(component, field).present?
      end
    end
  end

  # High confidence if the classical +component+ of +name+ has a grammar
  # field and its word contains no generic compound element (see
  # Tag::GENERIC_BASES and Tag::LIVING_BASES), medium otherwise: the label
  # "L." is sometimes given to compounds, but genuine Latin words can also
  # contain those elements (e.g. agricola)
  def self.classical_confidence(name, component)
    word = name.etymology(component, :particle).downcase
    generic = (Tag::GENERIC_BASES + Tag::LIVING_BASES).any? do |base|
      word.include?(base)
    end
    name.etymology(component, :grammar).present? && !generic ? 'high' : 'medium'
  end

  # Whether +predicate+ holds for +name+, treating errors as false
  def self.declares_gender?(name, predicate)
    name.public_send(predicate) ? true : false
  rescue StandardError
    false
  end

  # A proposal of the tag +slug+ decided from the etymology, with +basis+
  # and +confidence+, or none if the tag doesn't exist
  def self.declared_proposal(slug, basis, confidence = 'high')
    return [] unless Tag.exists?(slug: slug)

    [{ 'slug' => slug, 'confidence' => confidence, 'basis' => basis }]
  end

  # Names of the backends, as set in Rails.configuration.tagging_backend
  BACKENDS = %i[anthropic local].freeze

  def self.backend
    TaggingService::CachingBackend.wrap(base_backend)
  end

  def self.base_backend
    case Rails.configuration.tagging_backend
    when :anthropic ; TaggingService::AnthropicBackend
    when :local     ; TaggingService::LocalBackend
    else
      raise(
        Error,
        "Unknown tagging backend: #{Rails.configuration.tagging_backend} " \
          "(expected one of: #{BACKENDS.join(', ')})"
      )
    end
  end

  # Shared helpers available to all backends
  module Helpers
    GENDER_RANKS = %w[genus species subspecies].freeze

    # Assemble a compact text representation of the structured etymology
    # particles, falling back gracefully if fields are absent
    def etymology_text(name)
      if name.etymology?
        name.full_etymology(false).presence ||
          structured_etymology(name)
      else
        nil
      end
    end

    def structured_etymology(name)
      Name.etymology_particles.filter_map do |component|
        name.partial_etymology(component, false)
      end.join('; ').presence
    end

    # Gender of the genus of +name+ (a species or subspecies) as [slug,
    # source]: its accepted gender tag or, failing that, the single gender
    # declared in its etymology. Returns nil if unknown
    def genus_gender(name)
      genus = name.genus
      return if genus.nil? || genus == name

      accepted =
        genus.name_tags.joins(:tag)
             .where(status_int: NameTag.status.index(:accepted))
             .where(tags: { slug: Tag::GENDER_SLUGS }).pluck('tags.slug')
      if accepted.size == 1
        return [accepted.first, "accepted tag of #{genus.name}"]
      end

      declared = TaggingService.declared_genders(genus)
      return unless declared.size == 1

      [declared.first, "declared in the etymology of #{genus.name}"]
    end

    def gender_applicable?(name)
      GENDER_RANKS.include?(name.rank)
    end

    # Validate returned slugs against known tags, return only valid ones
    def valid_slugs
      @valid_slugs ||= Tag.pluck(:slug).to_set
    end

    def filter_proposals(proposals)
      proposals.select { |p| valid_slugs.include?(p['slug']) }
    end
  end
end

