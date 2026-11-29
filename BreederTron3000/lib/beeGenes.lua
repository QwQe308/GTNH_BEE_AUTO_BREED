local genes = {}

local function matchesAllele(actual, target)
    if type(target) ~= "table" then
        return actual == target
    end
    if type(actual) ~= "table" then
        return false
    end
    for key, value in pairs(target) do
        if actual[key] ~= value then
            return false
        end
    end
    return true
end

local function readable(bee)
    local individual = bee and bee.individual
    if individual and individual.active and individual.inactive then
        return individual
    end
end

function genes.areGenesEqual(individual)
    if not (individual and individual.active and individual.inactive) then
        return false
    end
    for gene, allele in pairs(individual.active) do
        if not matchesAllele(individual.inactive[gene], allele) then
            return false
        end
    end
    return true
end

function genes.isGeneticallyEquivalent(princess, drone, target, omitSpecies)
    local first, second = readable(princess), readable(drone)
    if not (first and second and target) then
        return false
    end
    for gene, allele in pairs(target) do
        if not (gene == "species" and omitSpecies)
            and not (matchesAllele(first.active[gene], allele) and matchesAllele(first.inactive[gene], allele)
                and matchesAllele(second.active[gene], allele) and matchesAllele(second.inactive[gene], allele)) then
            return false
        end
    end
    return true
end

function genes.hasTargetGenes(princess, drone, target, adjustTolerance)
    local first, second = readable(princess), readable(drone)
    if not (first and second and target) then
        return false
    end
    for gene, allele in pairs(target) do
        if gene ~= "species" and not (adjustTolerance and (gene == "temperatureTolerance" or gene == "humidityTolerance"))
            and not (matchesAllele(first.active[gene], allele) or matchesAllele(first.inactive[gene], allele)
                or matchesAllele(second.active[gene], allele) or matchesAllele(second.inactive[gene], allele)) then
            return false
        end
    end
    return true
end

function genes.getBeePureness(beeName, bee, uid)
    local individual = bee and bee.individual
    local active = individual and individual.active and individual.active.species
    local inactive = individual and individual.inactive and individual.inactive.species
    local pureness = 0
    if active and active.name == beeName and (not uid or active.uid == uid) then
        pureness = pureness + 1
    end
    if inactive and inactive.name == beeName and (not uid or inactive.uid == uid) then
        pureness = pureness + 1
    end
    return pureness
end
function genes.getGeneticScore(bee, targetGenes, speciesTarget, weightTable, activeBonus)
    local geneticScore = 0
    for gene, value in pairs(targetGenes) do
        local weight = weightTable[gene]
        local bonusExp = 1
        if gene == "species" then
            bonusExp = 0
            value = speciesTarget
        end
        if weight ~= nil then
            if matchesAllele(bee.individual.active[gene], value) then
                geneticScore = geneticScore + weight * activeBonus ^ bonusExp
            end
            if matchesAllele(bee.individual.inactive[gene], value) then
                geneticScore = geneticScore + weight
            end
        end
    end
    return geneticScore
end

return genes
