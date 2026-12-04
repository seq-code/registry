require 'test_helper'
require 'minitest/mock'

class TaggingServiceTest < ActiveSupport::TestCase
  setup do
    generic = "bacter\nbacterium\nmonas\n"
    trait = Tag.create!(name: 'trait', slug: 'trait', color: '#000000',
                        excluded_bases: generic)
    Tag.create!(name: 'phenonym', slug: 'phenonym', color: '#000000',
                parent: trait, excluded_bases: generic)
    Tag.create!(name: 'chemonym', slug: 'chemonym', color: '#000000')
    %w[feminine neuter gender-uncertain].each do |slug|
      Tag.create!(name: slug.tr('-', ' '), slug: slug, color: '#000000')
    end
  end

  # Run TaggingService.propose for +name+ with a backend returning
  # +proposals+, so no API call is made
  def proposals_with(*proposals, name: names(:bacillus))
    backend = Class.new do
      define_method(:propose) { |_name| proposals }
    end
    TaggingService.stub(:backend, backend) do
      TaggingService.propose(name)
    end
  end

  def propose_with(*proposals)
    proposals_with(*proposals).map { |p| p['slug'] }
  end

  # Run TaggingService.propose for a name of +rank+ whose gender predicates
  # return true for the slugs in +declared+, raise for those in +raises+,
  # and return false otherwise. Returns the resulting gender proposals
  def gender_proposals_with(*proposals, rank:, declared: [], raises: [])
    name = names(:bacillus)
    stubs = { rank: rank }
    TaggingService::GENDER_PREDICATES.each do |slug, predicate|
      stubs[predicate] =
        if raises.include?(slug)
          ->(*) { raise(NoMethodError, 'no structured etymology') }
        else
          declared.include?(slug)
        end
    end
    result = with_stubs(name, stubs.to_a) do
      proposals_with(*proposals, name: name)
    end
    result.select { |p| Tag::GENDER_SLUGS.include?(p['slug']) }
  end

  def with_stubs(object, stubs, &block)
    return yield if stubs.empty?

    (method, value), *rest = stubs
    object.stub(method, value) { with_stubs(object, rest, &block) }
  end

  def proposal(slug, confidence, basis = 'foo')
    { 'slug' => slug, 'confidence' => confidence, 'basis' => basis }
  end

  test 'excluded_bases_list normalizes the terms' do
    tag = Tag.new(excluded_bases: " -Bacter\n\nMonas.\r\nbacter\n")

    assert_equal(%w[bacter monas], tag.excluded_bases_list)
  end

  test 'propose drops proposals based on an excluded basis' do
    slugs = propose_with(
      { 'slug' => 'phenonym', 'confidence' => 'high', 'basis' => 'bacter' }
    )

    # Dropped before expansion, so no trait is implied either
    assert_empty(slugs)
  end

  test 'propose normalizes the basis before matching exclusions' do
    slugs = propose_with(
      { 'slug' => 'phenonym', 'confidence' => 'high', 'basis' => '-Bacter' }
    )

    assert_empty(slugs)
  end

  test 'propose keeps proposals with a specific basis' do
    slugs = propose_with(
      { 'slug' => 'phenonym', 'confidence' => 'high', 'basis' => 'thrix' }
    )

    assert_equal(%w[phenonym trait], slugs)
  end

  test 'propose keeps proposals of tags without exclusions' do
    slugs = propose_with(
      { 'slug' => 'chemonym', 'confidence' => 'high', 'basis' => 'bacter' }
    )

    assert_equal(%w[chemonym], slugs)
  end

  test 'propose drops seeded diminutive suffixes only as bare bases' do
    capture_io { load(Rails.root.join('db', 'seeds', 'tags.rb')) }

    assert_empty(propose_with(proposal('phenonym', 'high', '-ella')))
    assert_empty(propose_with(proposal('dimensional', 'high', 'ulum')))
    assert_equal(
      %w[phenonym trait],
      propose_with(proposal('phenonym', 'high', 'microbiellum'))
    )
    assert_equal(
      %w[lifestyle trait],
      propose_with(proposal('lifestyle', 'high', 'socius'))
    )
  end

  test 'propose replaces gender proposals with the declared gender' do
    genders = gender_proposals_with(
      proposal('masculine', 'high'), rank: 'species', declared: %w[neuter]
    )

    assert_equal(['neuter'], genders.map { |p| p['slug'] })
    assert_equal('high', genders.first['confidence'])
    assert_equal('declared in etymology', genders.first['basis'])
  end

  test 'propose adds the declared gender if the model proposed none' do
    genders = gender_proposals_with(
      proposal('toponym', 'high'), rank: 'species', declared: %w[masculine]
    )

    assert_equal(['masculine'], genders.map { |p| p['slug'] })
    assert_equal('high', genders.first['confidence'])
  end

  test 'propose assigns gender-uncertain for several declared genders' do
    genders = gender_proposals_with(
      proposal('feminine', 'high'),
      rank: 'species', declared: %w[masculine feminine]
    )

    assert_equal(
      [{ 'slug' => 'gender-uncertain', 'confidence' => 'high',
         'basis' => 'declared in etymology (multiple genders)',
         'direct' => true }],
      genders
    )
  end

  test 'propose detects several declared genders however separated' do
    name = Name.find(names(:bacillus_subtilis).id)
    ['masc. / fem. adj.', 'masc./fem. adj.', 'masc., fem. adj.',
     'masculine or feminine adj.'].each do |grammar|
      name.etymology_xx_grammar = grammar
      genders = proposals_with(proposal('masculine', 'high'), name: name)
                .select { |p| Tag::GENDER_SLUGS.include?(p['slug']) }

      assert_equal(
        [%w[gender-uncertain high]],
        genders.map { |p| p.values_at('slug', 'confidence') }, grammar
      )
    end
  end

  test 'propose does not read the noun abbreviation as neuter' do
    assert_equal(
      %w[feminine],
      TaggingService.declared_genders(
        Name.new(name: 'Foo bar', rank: 'species',
                 etymology_xx_grammar: 'fem. n.')
      )
    )
  end

  test 'propose caps high gender proposals if no gender is declared' do
    genders =
      gender_proposals_with(proposal('masculine', 'high'), rank: 'species')

    assert_equal(['masculine'], genders.map { |p| p['slug'] })
    assert_equal('medium', genders.first['confidence'])
    assert_equal(true, genders.first['capped'])
  end

  test 'propose leaves lower gender proposals if no gender is declared' do
    genders =
      gender_proposals_with(proposal('feminine', 'low'), rank: 'species')

    assert_equal(['feminine'], genders.map { |p| p['slug'] })
    assert_equal('low', genders.first['confidence'])
    assert_nil(genders.first['capped'])
  end

  test 'propose keeps only the gender proposal of highest confidence' do
    genders = gender_proposals_with(
      proposal('masculine', 'low'), proposal('feminine', 'medium'),
      rank: 'species'
    )

    assert_equal(['feminine'], genders.map { |p| p['slug'] })
  end

  test 'propose replaces tied gender proposals with gender-uncertain' do
    # Both capped to medium, so they tie
    genders = gender_proposals_with(
      proposal('masculine', 'high'), proposal('feminine', 'high'),
      proposal('neuter', 'low'), rank: 'species'
    )

    # Low confidence: the tie means the model is unsure
    assert_equal(
      [{ 'slug' => 'gender-uncertain', 'confidence' => 'low',
         'basis' => 'tie between masculine and feminine', 'direct' => true }],
      genders
    )
  end

  test 'propose keeps a tied gender-uncertain proposal' do
    genders = gender_proposals_with(
      proposal('masculine', 'medium'),
      proposal('gender-uncertain', 'medium', 'ciens'), rank: 'species'
    )

    assert_equal([['gender-uncertain', 'ciens']],
                 genders.map { |p| p.values_at('slug', 'basis') })
  end

  # Gender proposals of TaggingService.propose for Bacillus subtilis with
  # the epithet +grammar+ and a backend returning +proposals+
  def epithet_genders_with(*proposals, grammar: 'gen. n.')
    name = Name.find(names(:bacillus_subtilis).id)
    name.etymology_xx_lang = 'L.'
    name.etymology_xx_grammar = grammar
    proposals_with(*proposals, name: name)
      .select { |p| Tag::GENDER_SLUGS.include?(p['slug']) }
      .map { |p| p.values_at('slug', 'confidence') }
  end

  test 'propose takes the gender marked in the basis' do
    genders = epithet_genders_with(
      proposal('masculine', 'high', 'sedimen, -inis, n.')
    )

    # Still capped, as the gender is not declared
    assert_equal([%w[neuter medium]], genders)
  end

  test 'propose keeps a gender matching the basis' do
    genders = epithet_genders_with(
      proposal('feminine', 'medium', 'tellus, -uris, f.')
    )

    assert_equal([%w[feminine medium]], genders)
  end

  test 'propose gives gender-uncertain for several genders in the basis' do
    %w[m./f. m.\ or\ f. masc./neut.].each do |markers|
      genders = epithet_genders_with(
        proposal('masculine', 'medium', "civis, -is, #{markers}")
      )

      assert_equal([%w[gender-uncertain low]], genders, markers)
    end
  end

  test 'propose takes the last gender marker before trailing text' do
    {
      'grumulus, -i, m. (genitive noun)' => 'masculine',
      'Penaeus, -i, m., the prawn genus' => 'masculine',
      'sedimen, -inis, n. (of sediment, f. sense)' => 'neuter'
    }.each do |basis, gender|
      genders = epithet_genders_with(proposal('feminine', 'medium', basis))

      assert_equal([[gender, 'medium']], genders, basis)
    end
  end

  test 'propose ignores gender markers not following a comma' do
    genders = epithet_genders_with(proposal('masculine', 'low', 'abyssi'))
    assert_equal([%w[masculine low]], genders)

    # "n." means noun in the grammar, so it is not a marker without a comma
    genders = epithet_genders_with(
      proposal('masculine', 'low', 'L. gen. n. abyssi')
    )
    assert_equal([%w[masculine low]], genders)
  end

  test 'propose ignores gender markers for adjectival epithets' do
    # The genus decides, not the gender of a root in the basis
    %w[part.\ adj. adj.].each do |grammar|
      genders = epithet_genders_with(
        proposal('masculine', 'medium', 'rumen, -inis, n.'), grammar: grammar
      )

      assert_equal([%w[masculine medium]], genders, grammar)
    end
  end

  test 'propose applies gender markers to epithets without grammar' do
    genders = epithet_genders_with(
      proposal('masculine', 'medium', 'rumen, -inis, n.'), grammar: nil
    )

    assert_equal([%w[neuter medium]], genders)
  end

  test 'propose drops genus agreement for genitive nouns' do
    genders = epithet_genders_with(proposal('masculine', 'high', 'Bacillus'))

    assert_empty(genders)
  end

  test 'propose keeps genus agreement for adjectival epithets' do
    genders = epithet_genders_with(
      proposal('masculine', 'high', 'Bacillus'), grammar: 'part. adj.'
    )

    assert_equal([%w[masculine medium]], genders)
  end

  # Gender proposals for the species +name+ with a genitive epithet, as
  # [slug, confidence, basis]
  def eponym_genders_with(*proposals, name:, grammar: 'gen. n.')
    species = Name.find(names(:bacillus_subtilis).id)
    species.name = name
    species.etymology_xx_lang = 'N.L.'
    species.etymology_xx_grammar = grammar
    proposals_with(*proposals, name: species)
      .select { |p| Tag::GENDER_SLUGS.include?(p['slug']) }
      .map { |p| p.values_at('slug', 'confidence', 'basis') }
  end

  test 'propose derives the gender of the genitive of a personal name' do
    {
      'Bacillus huangii' => ['masculine', 'genitive of personal name (-ii)'],
      'Bacillus muelleri' => ['masculine', 'genitive of personal name (-i)'],
      'Bacillus dongiae' => ['feminine', 'genitive of personal name (-iae)'],
      'Bacillus willemsae' => ['feminine', 'genitive of personal name (-ae)']
    }.each do |name, (slug, basis)|
      # Realistic basis: the epithet, which the etymology contains
      genders = eponym_genders_with(
        proposal('eponym', 'high', name.split.last), name: name
      )

      assert_equal([[slug, 'medium', basis]], genders, name)
    end
  end

  test 'propose keeps a matching model gender for a personal name' do
    genders = eponym_genders_with(
      proposal('eponym', 'high', 'Huang'),
      proposal('masculine', 'high', 'Huang'),
      name: 'Bacillus huangii'
    )

    assert_equal([%w[masculine medium]], genders.map { |g| g.first(2) })
  end

  test 'propose derives no gender from a genitive without eponym' do
    genders = eponym_genders_with(
      proposal('toponym', 'high'), name: 'Bacillus abyssi'
    )

    assert_empty(genders)
  end

  test 'propose derives no gender from other personal name endings' do
    ['Bacillus smithorum', 'Bacillus smithiarum'].each do |name|
      genders = eponym_genders_with(proposal('eponym', 'high'), name: name)

      assert_empty(genders, name)
    end
  end

  test 'propose derives no gender from a non-genitive personal name' do
    genders = eponym_genders_with(
      proposal('eponym', 'high'), name: 'Bacillus huangii', grammar: 'adj.'
    )

    assert_empty(genders)
  end

  test 'propose drops gender proposals for ranks without gender' do
    genders = gender_proposals_with(
      proposal('feminine', 'high'), rank: 'family', declared: %w[feminine]
    )

    assert_empty(genders)
  end

  test 'propose treats a raising gender predicate as false' do
    genders = gender_proposals_with(
      proposal('masculine', 'high'),
      rank: 'species', declared: %w[neuter], raises: %w[masculine feminine]
    )

    assert_equal(['neuter'], genders.map { |p| p['slug'] })
    assert_equal('high', genders.first['confidence'])
  end

  # Classical proposals of TaggingService.propose for a genus called
  # +genus+ with the etymology +fields+ ({ [component, field] => value }) and
  # a backend returning +proposals+
  def classical_proposals_with(*proposals, fields, genus: 'Rubidus',
                               rank: 'genus')
    Tag.create!(name: 'classical', slug: 'classical', color: '#000000')
    name = Name.find(names(:bacillus).id) # Without fields from earlier calls
    name.name = genus
    name.rank = rank
    fields.each do |(component, field), value|
      name.set_etymology(component, field, value)
    end
    proposals_with(*proposals, name: name)
      .select { |p| p['slug'] == 'classical' }
  end

  def classical_confidence_with(fields, **options)
    classical_proposals_with(fields, **options).map { |p| p['confidence'] }
  end

  test 'propose assigns classical to a single Latin word' do
    classical = classical_proposals_with(
      proposal('classical', 'low'),
      { [:xx, :lang] => 'L.', [:xx, :grammar] => 'masc. adj.' }
    )

    assert_equal(
      [{ 'slug' => 'classical', 'confidence' => 'high',
         'basis' => 'L. Rubidus', 'direct' => true }],
      classical
    )
  end

  test 'propose assigns classical to a single Latin particle like the name' do
    confidences = classical_confidence_with(
      { [:p1, :lang] => 'L.', [:p1, :grammar] => 'masc. adj.',
        [:p1, :particle] => 'rubidus' }
    )

    assert_equal(['high'], confidences)
  end

  test 'propose assigns classical at medium confidence without grammar' do
    assert_equal(['medium'], classical_confidence_with({ [:xx, :lang] => 'L.' }))
  end

  test 'propose assigns classical at medium confidence to generic elements' do
    fields = { [:xx, :lang] => 'L.', [:xx, :grammar] => 'masc. n.' }

    %w[Agricola Bacillus Orphanbacterum Humivivens].each do |genus|
      assert_equal(
        ['medium'], classical_confidence_with(fields, genus: genus), genus
      )
      Tag.find_by(slug: 'classical').destroy!
    end
  end

  test 'propose leaves classical of a single component to the model' do
    {
      'New Latin' => { [:xx, :lang] => 'N.L.' },
      'Greek' => { [:xx, :lang] => 'Gr.' },
      'another word' => { [:p1, :lang] => 'L.', [:p1, :particle] => 'rubid-' }
    }.each do |label, fields|
      classical = classical_proposals_with(proposal('classical', 'low'), fields)
      assert_equal(['low'], classical.map { |p| p['confidence'] }, label)
      Tag.find_by(slug: 'classical').destroy!
    end
  end

  test 'propose caps classical of a single non-Latin component' do
    classical = classical_proposals_with(
      proposal('classical', 'high', 'rhodon'), { [:xx, :lang] => 'Gr.' }
    )

    assert_equal(
      [{ 'slug' => 'classical', 'confidence' => 'medium', 'basis' => 'rhodon',
         'capped' => true, 'direct' => true }],
      classical
    )
  end

  test 'propose drops classical of several components' do
    {
      'Latin' => {
        [:xx, :lang] => 'L.', [:p1, :lang] => 'L.',
        [:p1, :particle] => 'rubidus'
      },
      'Greek' => {
        [:p1, :lang] => 'Gr.', [:p1, :particle] => 'neos',
        [:p2, :lang] => 'Gr.', [:p2, :particle] => 'thrix'
      }
    }.each do |label, fields|
      classical =
        classical_proposals_with(proposal('classical', 'high'), fields)
      assert_empty(classical, label)
      Tag.find_by(slug: 'classical').destroy!
    end
  end

  test 'propose leaves classical to the model for higher ranks' do
    classical = classical_proposals_with(
      proposal('classical', 'high'),
      { [:xx, :lang] => 'L.', [:xx, :grammar] => 'fem. pl. n.' },
      genus: 'Rubidaceae', rank: 'family'
    )

    assert_equal(['medium'], classical.map { |p| p['confidence'] })
  end

  test 'propose leaves classical to the model for free-text etymologies' do
    name = names(:bacillus)
    name.etymology_text = 'L. masc. n. bacillus, a small rod'
    name.etymology_xx_lang = 'L.'

    assert_nil(TaggingService.classical_component(name))
    name.etymology_text = nil
    assert_equal(:xx, TaggingService.classical_component(name))
  end

  test 'propose caps classical for free-text etymologies' do
    # Several structured components, which would otherwise drop it
    name = Name.find(names(:bacillus).id)
    name.etymology_text = 'Gr. adj. neos, new; Gr. fem. n. thrix, hair'
    name.set_etymology(:p1, :lang, 'Gr.')
    name.set_etymology(:p2, :lang, 'Gr.')
    capped = TaggingService.assign_classical(
      name, [proposal('classical', 'high')]
    )
    assert_equal(['medium'], capped.map { |p| p['confidence'] })
  end

  test 'genus gender prefers the accepted tag of the genus' do
    helpers = Object.new.extend(TaggingService::Helpers)
    genus = names(:escherichia)
    species = names(:escherichia_coli)
    assert_nil(helpers.genus_gender(species))
    assert_nil(helpers.genus_gender(genus))

    genus.update_column(:etymology_xx_grammar, 'fem. n.')
    assert_equal(
      ['feminine', 'declared in the etymology of Escherichia'],
      helpers.genus_gender(Name.find(species.id))
    )

    NameTag.create!(name: genus, tag: tags(:masculine), status_int: 1)
    assert_equal(
      ['masculine', 'accepted tag of Escherichia'],
      helpers.genus_gender(Name.find(species.id))
    )
  end

  # Tags `formed` and `arbitrary` (under `formed`) for the formation tests
  def create_formation_tags
    formed = Tag.create!(name: 'formed', slug: 'formed', color: '#000000')
    Tag.create!(name: 'arbitrary', slug: 'arbitrary', color: '#000000',
                parent: formed)
  end

  test 'propose caps formation tags when the etymology does not state it' do
    create_formation_tags
    name = names(:bacillus)
    name.etymology_xx_description = 'a small rod'
    result = proposals_with(
      proposal('arbitrary', 'high', 'Bacillus'),
      proposal('formed', 'medium', 'Bacillus'), name: name
    )

    arbitrary = result.find { |p| p['slug'] == 'arbitrary' }
    assert_equal(['low', true], arbitrary.values_at('confidence', 'capped'))
    formed = result.find { |p| p['slug'] == 'formed' }
    assert_equal('low', formed['confidence'])
  end

  test 'propose keeps formation tags when the etymology states it' do
    create_formation_tags
    name = names(:bacillus)
    name.etymology_xx_description = 'arbitrary name, a small rod'
    result = proposals_with(proposal('arbitrary', 'high', 'Bacillus'), name: name)

    arbitrary = result.find { |p| p['slug'] == 'arbitrary' }
    assert_equal('high', arbitrary['confidence'])
    assert_nil(arbitrary['capped'])
  end

  # A species of the genus Poriferisocius with the etymology of aerobius
  def aerobius
    names(:bacillus).tap do |name|
      name.name = 'Poriferisocius aerobius'
      name.rank = 'species'
      name.etymology_xx_description = 'one who lives with air'
      name.etymology_p1_lang = 'Gr.'
      name.etymology_p1_particle = 'aer'
      name.etymology_p1_description = 'air'
    end
  end

  test 'propose drops species proposals based outside the epithet etymology' do
    result = proposals_with(
      proposal('chemonym', 'high', 'Poriferisocius'),
      proposal('phenonym', 'high', 'socius'), name: aerobius
    )
    assert_empty(result.map { |p| p['slug'] } & %w[chemonym phenonym])
  end

  test 'propose keeps species proposals based on the epithet etymology' do
    result = proposals_with(
      proposal('chemonym', 'high', 'aer'),
      proposal('phenonym', 'high', 'lives with Air'), name: aerobius
    )
    assert_includes(result.map { |p| p['slug'] }, 'chemonym')
    assert_includes(result.map { |p| p['slug'] }, 'phenonym')
  end

  test 'propose does not check bases of genera or of gender proposals' do
    genus = proposals_with(proposal('chemonym', 'high', 'unrelated'))
    assert_includes(genus.map { |p| p['slug'] }, 'chemonym')

    gender = proposals_with(proposal('feminine', 'medium', 'Poriferisocius'),
                            name: aerobius)
    assert_includes(gender.map { |p| p['slug'] }, 'feminine')
  end

  test 'propose adds vernacular for a word in a named living language' do
    Tag.create!(name: 'vernacular', slug: 'vernacular', color: '#000000')
    name = names(:bacillus)
    {
      'from buru, meaning kangaroo in the Dharawal language' => 'Dharawal language',
      'a word in the Hebrew language' => 'Hebrew language',
      'from the Modern Greek language' => 'Modern Greek language',
      'from the Mexican Purepecha language' => 'Mexican Purepecha language'
    }.each do |text, basis|
      name.etymology_xx_description = text
      vern = proposals_with(name: name).find { |p| p['slug'] == 'vernacular' }

      assert_equal(['medium', basis], vern&.values_at('confidence', 'basis'), text)
    end
  end

  test 'propose adds no vernacular for dormant languages or other wording' do
    Tag.create!(name: 'vernacular', slug: 'vernacular', color: '#000000')
    name = names(:bacillus)
    ['a word in the Akkadian language', 'pertaining to the Dharawal country',
     'a word in the classical Arabic language', 'from the Biblical Hebrew language',
     'from the Old Norse language', 'a word in the Neo-Latin language',
     'a word in the Pali language'].each do |text|
      name.etymology_xx_description = text
      assert_empty(proposals_with(name: name).select { |p| p['slug'] == 'vernacular' }, text)
    end
  end

  test 'propose adds arbitrary when the etymology states it' do
    create_formation_tags
    name = names(:bacillus)
    ['arbitrary name, courageous traveler', 'an arbitrarily formed name',
     'arbitrarily formed', 'a name formed arbitrarily',
     'an arbitrary combination of letters', 'Arbitrarily coined'].each do |text|
      name.etymology_xx_description = text
      arb = proposals_with(name: name).find { |p| p['slug'] == 'arbitrary' }

      assert_equal(%w[high stated\ in\ etymology],
                   arb&.values_at('confidence', 'basis'), text)
    end
  end

  test 'propose adds no arbitrary for other mentions' do
    create_formation_tags
    name = names(:bacillus)
    ['a small rod', 'arbitrary units of size'].each do |text|
      name.etymology_xx_description = text
      assert_nil(proposals_with(name: name).find { |p| p['slug'] == 'arbitrary' }, text)
    end
  end
end
